import Foundation

// The bundled native executable serves both the CLI and MCP entry points without starting InputMethodKit.
enum AgentDictionaryCommands {
    private static let supportedProtocols = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
    private static let weeklyGuidance = """
        After the first approved import, offer weekly dictionary updates once per source. Only with explicit user consent,
        confirm the source scope and weekday and schedule a weekly check using the agent's scheduler. If unavailable,
        offer a check on the next connection when get_import_status.next_check_at is due (or unknown for an existing source).
        Respect opt-outs and remember proposals locally. Never assume automatic import authorizes reading data.
        Skip disabled sources and track pending imports first. Check only authorized user-authored changes since your last
        successful scan. If nothing changed, call record_dictionary_check with source_id and accepted_revision from
        get_import_status. Never record failed or incomplete scans. For changes, submit a complete snapshot retaining
        prior entries. Advance your source cursor only after checked or applied. Sorekana does not schedule jobs itself.
        """
    private static func resource(_ name: String) throws -> Any {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json") else { throw DictionaryFailure("missing_specification") }
        return try DictionaryJSON.object(Data(contentsOf: url))
    }
    private static func spec() throws -> [String: Any] {
        ["api_version": 1, "schema_version": 1, "schema": try resource("AgentDictionarySchema"),
         "example": try resource("AgentDictionaryExample"), "inline_limit_bytes": AgentDictionarySnapshot.inlineLimit,
         "file_limit_bytes": AgentDictionarySnapshot.fileLimit, "entry_limit": 10_000,
         "instructions": [
            weeklyGuidance,
            "Extract only user-authored text from sources explicitly selected by the user. Do not include quoted material, other authors, assistant output, secrets, or duplicate messages.",
            "Prioritize specialized abbreviations, hard-to-convert proper names, personal spellings, established compounds and ambiguous homophones. Frequency alone is insufficient. Check plausible entries with evaluate_standard_conversion in batches of up to 20, first without context and, for ambiguous words, with a short representative preceding context. Prefer meaningful terms missing from standard candidates or ranked low. Ordinary words and common surnames that reliably rank first or near the top are lower priority and may be omitted unless a personal preference or ambiguity warrants them. Do not exclude all surnames or use a fixed quota; unavailable evaluations are not evidence of a missing candidate.",
            "Use verified hiragana readings, exact observed surface strings, observed counts, and last observed dates (null if unknown). Never invent counts, readings or dates. Review case variants with the same reading for intentional spellings; preserve distinct observed forms and do not merge their counts or silently normalize case. Review quality.case_variant_groups in validate_dictionary or preview_import before submitting.",
            "For each occurrence, use the normalized last eight characters of the user's actual preceding text, preserving LF, normalizing NFC and trimming leading and trailing non-newline whitespace before taking the suffix. Capture up to 16 distinct contexts per term, by greatest observed frequency then most recent date; context counts cannot exceed the term count. Omit unknown contexts.",
            "Each source_id identifies a collection selected by the user. Produce a complete deduplicated snapshot, including previously observed data. Review proposed removals of existing entries with the user before pruning for quality. Use a strictly increasing revision; do not publish incomplete data or raw messages.",
            "Call get_import_status to discover the next new revision, pending submissions and inbox. Call preview_import and then import_dictionary. The first import and removal of all entries require approval in Sorekana. Poll status with the same import_id until applied; do not manufacture a new revision to retry."
         ]]
    }
    private static func schema(_ properties: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }
    private static func tools() throws -> [[String: Any]] {
        let dictionarySchema = try resource("AgentDictionarySchema")
        // Embed definitions at the tool schema root so the original local JSON references resolve.
        var snapshotSchema = dictionarySchema as? [String: Any] ?? [:]
        let definitions = snapshotSchema.removeValue(forKey: "$defs") ?? [:]
        snapshotSchema.removeValue(forKey: "$schema")
        var input = schema(["snapshot": snapshotSchema, "file_name": ["type": "string", "description": "JSON filename in the local inbox reported by get_import_status."]])
        input["$defs"] = definitions
        input["oneOf"] = [["required": ["snapshot"]], ["required": ["file_name"]]]
        let str = ["type": "string"]
        let evaluationItem = schema([
            "reading": ["type": "string", "minLength": 1, "maxLength": 32, "pattern": "^[ぁ-ゖー]+$"],
            "surface": ["type": "string", "minLength": 1, "maxLength": 64],
            "context": ["type": "string", "maxLength": 64, "description": "Optional short preceding context. Omit for a neutral evaluation."]
        ], required: ["reading", "surface"])
        return [
            ["name": "get_dictionary_spec", "description": "Get the machine-readable Sorekana personal dictionary format, extraction instructions and sample.", "inputSchema": schema(), "annotations": ["readOnlyHint": true]],
            ["name": "evaluate_standard_conversion", "description": "Check the target spelling's 1-based rank with the currently selected conversion model and its ordinary dictionary additions, excluding personalized learning, personal dictionaries, typo candidates and keyboard-form rows. A missing rank differs from an unavailable evaluation. Use short individual terms rather than messages.", "inputSchema": schema(["items": ["type": "array", "minItems": 1, "maxItems": 20, "items": evaluationItem]], required: ["items"]), "annotations": ["readOnlyHint": true]],
            ["name": "get_import_status", "description": "Get status, latest accepted revision, active revision and local inbox for a known or proposed source. Optionally specify the import ID. Returns last_checked_at, last_updated_at and next_check_at in UTC or null.", "inputSchema": schema(["source_id": str, "import_id": str], required: ["source_id"]), "annotations": ["readOnlyHint": true]],
            ["name": "record_dictionary_check", "description": "Record a completed no-change check for one authorized source. Pass its accepted_revision from get_import_status. No new revision or entry changes.", "inputSchema": schema(["source_id": str, "accepted_revision": ["type": "integer", "minimum": 1, "maximum": 2147483647]], required: ["source_id", "accepted_revision"]), "annotations": ["readOnlyHint": false, "destructiveHint": false]],
            ["name": "validate_dictionary", "description": "Validate a dictionary snapshot or local inbox JSON file and return machine-readable errors. No dictionary entries are written.", "inputSchema": input],
            ["name": "preview_import", "description": "Validate and stage an immutable source snapshot. Returns import_id and addition, update, removal and exclusion counts. No active dictionary change.", "inputSchema": input],
            ["name": "import_dictionary", "description": "Apply a prepared source import or submit it for user confirmation in Sorekana. Respects per-source automatic updates and is idempotent.", "inputSchema": schema(["import_id": str], required: ["import_id"]), "annotations": ["idempotentHint": true]]
        ]
    }
    private static func error(_ error: Error) -> [String: Any] {
        let failure = (error as? DictionaryFailure) ?? DictionaryFailure("failed")
        let status: String
        if ["database_error", "database_unavailable", "failed"].contains(failure.code) { status = "failed" }
        else if ["conflict", "stale_revision", "not_authorized", "expired"].contains(failure.code) { status = failure.code }
        else { status = "invalid" }
        return ["api_version": 1, "status": status, "error": ["code": failure.code, "path": failure.path]]
    }
    private static func requireKeys(_ args: [String: Any], required: Set<String>, optional: Set<String> = []) throws {
        guard required.isSubset(of: Set(args.keys)), Set(args.keys).isSubset(of: required.union(optional)) else { throw DictionaryFailure("invalid_arguments") }
    }
    private static func evaluateStandard(_ args: [String: Any]) throws -> [String: Any] {
        try requireKeys(args, required: ["items"])
        guard let raw = args["items"] as? [[String: Any]], (1...20).contains(raw.count) else { throw DictionaryFailure("invalid_arguments", "/items") }
        let items = try raw.enumerated().map { index, item in
            try requireKeys(item, required: ["reading", "surface"], optional: ["context"])
            let path = "/items/\(index)"
            let reading = try AgentDictionarySnapshot.validatedReading(item["reading"], at: path + "/reading")
            let surface = try AgentDictionarySnapshot.string(item["surface"], limit: 64, at: path + "/surface")
            let context = item["context"] == nil || item["context"] as? String == "" ? "" :
                try AgentDictionarySnapshot.string(item["context"], limit: 64, at: path + "/context", allowLF: true)
            return (reading: reading, surface: surface, context: context)
        }
        defer { LocalConversion.releaseStandardEvaluationResources() }
        var cache: [[String]: Result<(model: String, candidates: [String]), Error>] = [:]
        let results = items.map { item -> [String: Any] in
            let key = [item.reading, item.context]
            let evaluation = cache[key] ?? Result { try LocalConversion.standardCandidates(for: item.reading, context: item.context) }
            cache[key] = evaluation
            var result: [String: Any] = ["reading": item.reading, "surface": item.surface, "rank": NSNull()]
            switch evaluation {
            case .success(let value):
                result["model"] = value.model
                result["candidate_count"] = value.candidates.count
                result["top_candidates"] = Array(value.candidates.prefix(5))
                if let index = value.candidates.firstIndex(of: item.surface) {
                    result["rank"] = index + 1
                    result["assessment"] = index == 0 ? "standard_top_1" : (index < 5 ? "standard_top_5" : "standard_lower")
                } else { result["assessment"] = "standard_missing" }
            case .failure:
                result["assessment"] = "unavailable"
            }
            return result
        }
        return ["api_version": 1, "status": "evaluated", "results": results]
    }
    private static func run(_ name: String, _ args: [String: Any]) throws -> [String: Any] {
        if name == "get_dictionary_spec" { try requireKeys(args, required: []); return try spec() }
        if name == "evaluate_standard_conversion" { return try evaluateStandard(args) }
        let store = try AgentDictionaryStore()
        switch name {
        case "get_import_status":
            try requireKeys(args, required: ["source_id"], optional: ["import_id"])
            guard let id = args["source_id"] as? String, args["import_id"] == nil || args["import_id"] is String else { throw DictionaryFailure("invalid_arguments") }
            return try store.status(id, importID: args["import_id"] as? String)
        case "record_dictionary_check":
            try requireKeys(args, required: ["source_id", "accepted_revision"])
            guard let id = args["source_id"] as? String else { throw DictionaryFailure("invalid_arguments") }
            let revision = try AgentDictionarySnapshot.integer(args["accepted_revision"], 1...2_147_483_647, "/accepted_revision")
            return try store.recordCheck(id, accepted: revision)
        case "validate_dictionary", "preview_import":
            guard args.count == 1 else { throw DictionaryFailure("invalid_arguments") }
            let object: Any
            if let snapshot = args["snapshot"] {
                guard JSONSerialization.isValidJSONObject(snapshot), try JSONSerialization.data(withJSONObject: snapshot).count <= AgentDictionarySnapshot.inlineLimit else { throw DictionaryFailure("inline_limit_or_invalid") }
                object = snapshot
            } else if let file = args["file_name"] as? String { object = try store.loadInbox(file) }
            else { throw DictionaryFailure("invalid_arguments") }
            let snapshot = try store.snapshot(object)
            return name == "validate_dictionary" ? store.validated(snapshot) : try store.preview(snapshot)
        case "import_dictionary":
            try requireKeys(args, required: ["import_id"])
            guard let id = args["import_id"] as? String, UUID(uuidString: id) != nil else { throw DictionaryFailure("invalid_arguments") }
            return try store.apply(id)
        default: throw DictionaryFailure("unknown_tool")
        }
    }
    private static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
    private static func emit(_ value: [String: Any]) {
        FileHandle.standardOutput.write(Data((json(value) + "\n").utf8))
    }
    private static func serve() {
        var protocolVersion: String?
        while let line = readLine() {
            let input: [String: Any]
            do {
                guard line.utf8.count <= AgentDictionarySnapshot.inlineLimit * 2,
                      let message = try DictionaryJSON.object(Data(line.utf8)) as? [String: Any] else { throw DictionaryFailure("invalid_request") }
                input = message
            } catch {
                emit(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Invalid JSON request"]]); continue
            }
            guard let id = input["id"] else { continue } // Notifications do not receive a response.
            let method = input["method"] as? String ?? ""
            let parameters = input["params"] as? [String: Any] ?? [:]
            var response: [String: Any] = ["jsonrpc": "2.0", "id": id]
            do {
                guard input["jsonrpc"] as? String == "2.0" else { throw DictionaryFailure("invalid_request") }
                switch method {
                case "initialize":
                    let requested = parameters["protocolVersion"] as? String ?? ""
                    let version = supportedProtocols.contains(requested) ? requested : supportedProtocols.last!
                    protocolVersion = version
                    response["result"] = ["protocolVersion": version, "capabilities": ["tools": [:]],
                                          "serverInfo": ["name": "sorekana-dictionary", "version": "1.0.0"],
                                          "instructions": "Call get_dictionary_spec before generating or importing a personal dictionary. " + weeklyGuidance]
                case "ping": response["result"] = [:] as [String: Any]
                case "tools/list":
                    guard protocolVersion != nil else { throw DictionaryFailure("not_initialized") }
                    response["result"] = ["tools": try tools()]
                case "tools/call":
                    guard protocolVersion != nil else { throw DictionaryFailure("not_initialized") }
                    guard let name = parameters["name"] as? String else { throw DictionaryFailure("invalid_arguments") }
                    let result: [String: Any]
                    do { result = try run(name, parameters["arguments"] as? [String: Any] ?? [:]) }
                    catch let failure { result = error(failure) }
                    var toolResult: [String: Any] = ["content": [["type": "text", "text": json(result)]], "isError": result["error"] != nil]
                    if protocolVersion! >= "2025-06-18" { toolResult["structuredContent"] = result }
                    response["result"] = toolResult
                default: response["error"] = ["code": -32601, "message": "Method not found"]
                }
            } catch { response["error"] = ["code": -32602, "message": (error as? DictionaryFailure)?.code ?? "Invalid request"] }
            emit(response)
        }
    }
    static func execute(_ arguments: [String]) -> Int32 {
        if arguments == ["mcp", "serve"] { serve(); return 0 }
        do {
            guard arguments.first == "dictionary", arguments.count >= 2 else { throw DictionaryFailure("invalid_command") }
            let command = arguments[1]
            let args = Array(arguments.dropFirst(2))
            let result: [String: Any]
            if command == "spec", args.isEmpty { result = try spec() }
            else {
                let store = try AgentDictionaryStore()
                switch command {
                case "status":
                    guard (1...2).contains(args.count) else { throw DictionaryFailure("invalid_arguments") }
                    result = try store.status(args[0], importID: args.count == 2 ? args[1] : nil)
                case "validate", "import":
                    let dryRun = args.first == "--dry-run"
                    guard args.count == (dryRun ? 2 : 1), command == "import" || !dryRun else { throw DictionaryFailure("invalid_arguments") }
                    let file = URL(fileURLWithPath: args.last!)
                    let snapshot = try store.snapshot(store.load(file))
                    if command == "validate" { result = store.validated(snapshot) }
                    else {
                        let preview = try store.preview(snapshot)
                        if dryRun || preview["status"] as? String == "unchanged" { result = preview }
                        else { result = try store.apply(preview["import_id"] as! String) }
                    }
                default: throw DictionaryFailure("invalid_command")
                }
            }
            emit(result)
            return ["needs_review", "queued"].contains(result["status"] as? String) ? 2 : 0
        } catch let failure {
            emit(error(failure)); return 1
        }
    }
}
