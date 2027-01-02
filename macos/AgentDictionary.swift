import CryptoKit
import CoreFoundation
import Foundation
import SQLite3

struct DictionaryFailure: Error {
    let code: String
    let path: String
    init(_ code: String, _ path: String = "") { self.code = code; self.path = path }
}

struct AgentDictionarySnapshot: Codable {
    struct Context: Codable, Equatable {
        let short: String
        let long: String
        let count: Int
        let lastSeen: String?
    }
    struct Entry: Codable, Equatable {
        let reading: String
        let surface: String
        let count: Int
        let lastSeen: String?
        let contexts: [Context]
    }
    let source: String
    let revision: Int
    let generatedOn: String
    let entries: [Entry]

    static let inlineLimit = 1_048_576
    // A fully populated snapshot can include 160,000 contexts. The limit also bounds parsing memory.
    static let fileLimit = 128 * 1024 * 1024

    static func validSource(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count) && value.range(of: "^[a-z0-9][a-z0-9._-]*$", options: .regularExpression) != nil
            && value.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || [46, 95, 45].contains($0) }
    }

    static func decode(_ value: Any, key: SymmetricKey) throws -> Self {
        let object = try fields(value, ["schema_version", "source_id", "revision", "generated_on", "entries"], "")
        guard try integer(object["schema_version"], 1...1, "/schema_version") == 1 else { throw DictionaryFailure("unsupported_schema") }
        guard let source = object["source_id"] as? String, validSource(source) else { throw DictionaryFailure("invalid_source", "/source_id") }
        let revision = try integer(object["revision"], 1...2_147_483_647, "/revision")
        let generated = try date(object["generated_on"], "/generated_on", optional: false)!
        guard let raw = object["entries"] as? [Any], raw.count <= 10_000 else { throw DictionaryFailure("entry_limit", "/entries") }
        var entryKeys: Set<[String]> = []
        var entries: [Entry] = []
        for (index, item) in raw.enumerated() {
            let path = "/entries/\(index)"
            let entry = try fields(item, ["reading", "surface", "count", "last_seen", "contexts"], path)
            let reading = try validatedReading(entry["reading"], at: path + "/reading")
            let surface = try string(entry["surface"], limit: 64, at: path + "/surface")
            guard entryKeys.insert([reading, surface]).inserted else { throw DictionaryFailure("duplicate_entry", path) }
            let count = try integer(entry["count"], 1...1_000_000_000, path + "/count")
            let lastSeen = try date(entry["last_seen"], path + "/last_seen")
            if let lastSeen, lastSeen > generated { throw DictionaryFailure("invalid_date_order", path + "/last_seen") }
            guard let rawContexts = entry["contexts"] as? [Any], rawContexts.count <= 16 else { throw DictionaryFailure("context_limit", path + "/contexts") }
            var contexts: [Context] = []
            var seen: Set<String> = []
            var total = 0
            for (position, item) in rawContexts.enumerated() {
                let contextPath = path + "/contexts/\(position)"
                let context = try fields(item, ["left_context", "count", "last_seen"], contextPath)
                let left = try string(context["left_context"], limit: 64, at: contextPath + "/left_context", allowLF: true)
                guard left.count <= 8, seen.insert(left).inserted else { throw DictionaryFailure("invalid_or_duplicate_context", contextPath) }
                let uses = try integer(context["count"], 1...1_000_000_000, contextPath + "/count")
                total += uses
                let day = try date(context["last_seen"], contextPath + "/last_seen")
                if let day, lastSeen == nil || day > lastSeen! { throw DictionaryFailure("invalid_date_order", contextPath + "/last_seen") }
                contexts.append(Context(short: CandidateHistory.contextKey3(left, using: key), long: CandidateHistory.contextKey8(left, using: key), count: uses, lastSeen: day))
            }
            guard total <= count else { throw DictionaryFailure("context_count_exceeds_entry", path + "/contexts") }
            contexts.sort { ($0.long, $0.short) < ($1.long, $1.short) }
            entries.append(Entry(reading: reading, surface: surface, count: count, lastSeen: lastSeen, contexts: contexts))
        }
        entries.sort { ($0.reading, $0.surface) < ($1.reading, $1.surface) }
        return Self(source: source, revision: revision, generatedOn: generated, entries: entries)
    }

    private static func fields(_ value: Any, _ keys: Set<String>, _ path: String) throws -> [String: Any] {
        guard let result = value as? [String: Any], Set(result.keys) == keys else { throw DictionaryFailure("invalid_fields", path) }
        return result
    }
    static func integer(_ value: Any?, _ range: ClosedRange<Int>, _ path: String) throws -> Int {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let result = Int(exactly: number.doubleValue), range.contains(result) else { throw DictionaryFailure("invalid_integer", path) }
        return result
    }
    static func validatedReading(_ value: Any?, at path: String) throws -> String {
        let reading = try string(value, limit: 32, at: path)
        guard reading.unicodeScalars.allSatisfy({ (0x3041...0x3096).contains($0.value) || $0.value == 0x30FC }) else {
            throw DictionaryFailure("invalid_reading", path)
        }
        return reading
    }
    static func string(_ value: Any?, limit: Int, at path: String, allowLF: Bool = false) throws -> String {
        guard let value = value as? String, (1...limit).contains(value.unicodeScalars.count),
              value.utf8.elementsEqual(value.precomposedStringWithCanonicalMapping.utf8),
              value == value.trimmingCharacters(in: allowLF ? .whitespaces : .whitespacesAndNewlines),
              value.unicodeScalars.allSatisfy({ scalar in
                  if allowLF && scalar.value == 10 { return true }
                  switch scalar.properties.generalCategory {
                  case .control, .privateUse, .lineSeparator, .paragraphSeparator: return false
                  default: return true
                  }
              }) else { throw DictionaryFailure("invalid_string", path) }
        return value
    }

    static func caseVariantGroups(_ entries: [Entry]) -> [[Entry]] {
        Dictionary(grouping: entries) { entry in
            [entry.reading, entry.surface.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))]
        }.values.filter { $0.count > 1 }
            .map { $0.sorted { $0.surface < $1.surface } }
            .sorted { ($0[0].reading, $0[0].surface) < ($1[0].reading, $1[0].surface) }
    }

    var quality: [String: Any] {
        let groups = Self.caseVariantGroups(entries)
        return ["case_variant_group_count": groups.count,
                "case_variant_groups": groups.prefix(20).map { group in
                    ["reading": group[0].reading, "variant_count": group.count,
                     "variants": group.prefix(20).map { ["surface": $0.surface, "count": $0.count] as [String: Any] }] as [String: Any]
                }]
    }
    private static func date(_ value: Any?, _ path: String, optional: Bool = true) throws -> String? {
        if optional, value is NSNull { return nil }
        guard let value = value as? String, value.utf8.count == 10,
              value.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil else { throw DictionaryFailure("invalid_date", path) }
        guard let parsed = dateFormatter.date(from: value), dateFormatter.string(from: parsed) == value else { throw DictionaryFailure("invalid_date", path) }
        return value
    }
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }()
    static func encoded<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}

// JSONSerialization silently accepts duplicate object keys. Validate the original bytes before decoding.
enum DictionaryJSON {
    static func object(_ data: Data) throws -> Any {
        var scanner = Scanner(bytes: Array(data))
        try scanner.value(depth: 0)
        scanner.space()
        guard scanner.index == scanner.bytes.count else { throw DictionaryFailure("invalid_json") }
        do { return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) }
        catch { throw DictionaryFailure("invalid_json") }
    }
    private struct Scanner {
        let bytes: [UInt8]
        var index = 0
        var next: UInt8? { index < bytes.count ? bytes[index] : nil }
        mutating func space() { while let next, [9, 10, 13, 32].contains(next) { index += 1 } }
        mutating func take(_ byte: UInt8) -> Bool { space(); guard next == byte else { return false }; index += 1; return true }
        mutating func string() throws -> Range<Int> {
            space()
            let start = index
            guard take(34) else { throw DictionaryFailure("invalid_json") }
            while let byte = next {
                index += 1
                if byte == 34 { return start..<index }
                if byte == 92 { guard next != nil else { break }; index += 1 }
            }
            throw DictionaryFailure("invalid_json")
        }
        mutating func value(depth: Int) throws {
            guard depth < 64 else { throw DictionaryFailure("json_depth") }
            space()
            if take(123) {
                if take(125) { return }
                var seen: Set<String> = []
                repeat {
                    let range = try string()
                    guard let key = try? JSONDecoder().decode(String.self, from: Data(bytes[range])), seen.insert(key).inserted else { throw DictionaryFailure("duplicate_or_invalid_key") }
                    guard take(58) else { throw DictionaryFailure("invalid_json") }
                    try value(depth: depth + 1)
                } while take(44)
                guard take(125) else { throw DictionaryFailure("invalid_json") }
            } else if take(91) {
                if take(93) { return }
                repeat { try value(depth: depth + 1) } while take(44)
                guard take(93) else { throw DictionaryFailure("invalid_json") }
            } else if next == 34 {
                _ = try string()
            } else {
                let start = index
                while let byte = next, ![9, 10, 13, 32, 44, 93, 125].contains(byte) { index += 1 }
                guard start < index else { throw DictionaryFailure("invalid_json") }
            }
        }
    }
}

private final class DictionaryDB {
    private let handle: OpaquePointer
    init(_ url: URL, readOnly: Bool = false) throws {
        var db: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(url.path, &db, flags | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let db else {
            sqlite3_close(db); throw DictionaryFailure("database_unavailable")
        }
        handle = db
        sqlite3_busy_timeout(db, readOnly ? 25 : 5000)
    }
    deinit { sqlite3_close(handle) }
    @discardableResult func run(_ sql: String, _ values: [String] = []) throws -> [[String]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw DictionaryFailure("database_error") }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else { throw DictionaryFailure("database_error") }
        }
        var rows: [[String]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                rows.append((0..<sqlite3_column_count(statement)).map { index in sqlite3_column_text(statement, index).map { String(cString: $0) } ?? "" })
            case SQLITE_DONE: return rows
            default: throw DictionaryFailure("database_error")
            }
        }
    }
    func transaction<T>(_ action: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do { let result = try action(); try run("COMMIT"); return result }
        catch { _ = try? run("ROLLBACK"); throw error }
    }
}

final class AgentDictionaryStore {
    struct Source {
        let id: String
        let enabled: Bool
        let automatic: Bool
        let accepted: Int
        let active: Int
        let previous: Int
        let deleted: Bool
    }
    struct Submission {
        let id: String
        let source: String
        let revision: Int
        let status: String
        let digest: String
        let baseAccepted: Int
        let baseActive: Int
        let diff: String
    }
    struct VisibleEntry {
        let entry: AgentDictionarySnapshot.Entry
        let excluded: Bool
        let change: String?
    }
    private let db: DictionaryDB
    private let key: SymmetricKey
    let inbox: URL
    private static func directory() throws -> URL { try LocalConversion.assetDirectory().appendingPathComponent("agent-dictionaries", isDirectory: true) }

    init(readOnly: Bool = false) throws {
        let directory = try Self.directory()
        inbox = directory.appendingPathComponent("inbox", isDirectory: true)
        if !readOnly {
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let db = try DictionaryDB(directory.appendingPathComponent("dictionary.sqlite3"), readOnly: readOnly)
        self.db = db
        if !readOnly {
            try db.run("PRAGMA journal_mode=WAL")
            try db.run("PRAGMA secure_delete=ON")
            try db.transaction {
                try db.run("CREATE TABLE IF NOT EXISTS secret (id INTEGER PRIMARY KEY, value TEXT NOT NULL)")
                try db.run("INSERT OR IGNORE INTO secret VALUES (1, lower(hex(randomblob(32))))")
                try db.run("""
                    CREATE TABLE IF NOT EXISTS sources (
                        id TEXT PRIMARY KEY, enabled INTEGER NOT NULL DEFAULT 1, automatic INTEGER NOT NULL DEFAULT 0,
                        accepted INTEGER NOT NULL DEFAULT 0, active INTEGER NOT NULL DEFAULT 0,
                        previous INTEGER NOT NULL DEFAULT -1, deleted INTEGER NOT NULL DEFAULT 0)
                    """)
                try db.run("""
                    CREATE TABLE IF NOT EXISTS source_checks (
                        source TEXT PRIMARY KEY, checked INTEGER NOT NULL, updated INTEGER)
                    """)
                try db.run("""
                    CREATE TABLE IF NOT EXISTS submissions (
                        id TEXT PRIMARY KEY, source TEXT NOT NULL, revision INTEGER NOT NULL, status TEXT NOT NULL,
                        digest TEXT NOT NULL, base_accepted INTEGER NOT NULL, base_active INTEGER NOT NULL,
                        diff TEXT NOT NULL, created INTEGER NOT NULL DEFAULT (unixepoch()), UNIQUE(source, revision))
                    """)
                try db.run("""
                    CREATE TABLE IF NOT EXISTS entries (
                        submission TEXT NOT NULL, reading TEXT NOT NULL, surface TEXT NOT NULL, data TEXT NOT NULL,
                        PRIMARY KEY(submission, reading, surface)) WITHOUT ROWID
                    """)
                try db.run("CREATE INDEX IF NOT EXISTS entries_reading ON entries(reading, submission)")
                try db.run("""
                    CREATE TABLE IF NOT EXISTS exclusions (
                        source TEXT NOT NULL, reading TEXT NOT NULL, surface TEXT NOT NULL,
                        PRIMARY KEY(source, reading, surface)) WITHOUT ROWID
                    """)
            }
        }
        guard let secret = try db.run("SELECT value FROM secret WHERE id=1").first?.first, secret.count == 64 else { throw DictionaryFailure("database_error") }
        key = SymmetricKey(data: Data(secret.utf8))
    }

    func snapshot(_ object: Any) throws -> AgentDictionarySnapshot { try AgentDictionarySnapshot.decode(object, key: key) }
    func load(_ file: URL, limit: Int = AgentDictionarySnapshot.fileLimit, noFollow: Bool = false) throws -> Any {
        let descriptor = open(file.path, O_RDONLY | O_NONBLOCK | (noFollow ? O_NOFOLLOW : 0))
        guard descriptor >= 0 else { throw DictionaryFailure("file_unavailable") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= limit else { throw DictionaryFailure("invalid_file_or_size") }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(1_048_576, limit + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= limit else { throw DictionaryFailure("file_limit") }
        }
        return try DictionaryJSON.object(data)
    }
    func loadInbox(_ name: String) throws -> Any {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
              name.hasSuffix(".json"), name.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control }),
              inbox.resolvingSymlinksInPath().standardizedFileURL.path == inbox.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent("inbox").standardizedFileURL.path else { throw DictionaryFailure("invalid_file_name") }
        return try load(inbox.appendingPathComponent(name), noFollow: true)
    }

    private static func source(_ row: [String]) -> Source {
        Source(id: row[0], enabled: row[1] == "1", automatic: row[2] == "1", accepted: Int(row[3]) ?? 0,
               active: Int(row[4]) ?? 0, previous: Int(row[5]) ?? -1, deleted: row[6] == "1")
    }
    private static func submission(_ row: [String]) -> Submission {
        Submission(id: row[0], source: row[1], revision: Int(row[2]) ?? 0, status: row[3], digest: row[4],
                   baseAccepted: Int(row[5]) ?? 0, baseActive: Int(row[6]) ?? 0, diff: row[7])
    }
    func sources() throws -> [Source] { try db.run("SELECT id,enabled,automatic,accepted,active,previous,deleted FROM sources ORDER BY id").map(Self.source) }
    func source(_ id: String) throws -> Source? { try db.run("SELECT id,enabled,automatic,accepted,active,previous,deleted FROM sources WHERE id=?", [id]).first.map(Self.source) }
    func submission(_ id: String) throws -> Submission? {
        try db.run("SELECT id,source,revision,status,digest,base_accepted,base_active,diff FROM submissions WHERE id=?", [id]).first.map(Self.submission)
    }
    func pending(_ source: String) throws -> [Submission] {
        try db.run("SELECT id,source,revision,status,digest,base_accepted,base_active,diff FROM submissions WHERE source=? AND status IN ('ready','needs_review') AND created >= unixepoch()-604800 ORDER BY revision DESC", [source]).map(Self.submission)
    }
    private func revision(_ source: String, _ revision: Int) throws -> Submission? {
        try db.run("SELECT id,source,revision,status,digest,base_accepted,base_active,diff FROM submissions WHERE source=? AND revision=?", [source, String(revision)]).first.map(Self.submission)
    }
    private func entryRows(_ id: String) throws -> [AgentDictionarySnapshot.Entry] {
        try db.run("SELECT data FROM entries WHERE submission=? ORDER BY reading,surface", [id]).map { try JSONDecoder().decode(AgentDictionarySnapshot.Entry.self, from: Data($0[0].utf8)) }
    }
    func visibleEntries(_ source: String, submission id: String? = nil) throws -> [VisibleEntry] {
        guard let state = try self.source(source) else { return [] }
        let activeID = try revision(source, state.active)?.id
        guard let id = id ?? activeID, try submission(id)?.source == source else { return [] }
        let excluded = Set(try db.run("SELECT reading,surface FROM exclusions WHERE source=?", [source]))
        let entries = try entryRows(id)
        if id == activeID {
            return entries.map { VisibleEntry(entry: $0, excluded: excluded.contains([$0.reading, $0.surface]), change: nil) }
        }
        let previous = try activeID.map(entryRows) ?? []
        let old = Dictionary(uniqueKeysWithValues: previous.map { ([$0.reading, $0.surface], $0) })
        let new = Set(entries.map { [$0.reading, $0.surface] })
        let changes = entries.map { entry -> VisibleEntry in
            let key = [entry.reading, entry.surface]
            let change = old[key].map { $0 == entry ? "unchanged" : "updated" } ?? "added"
            return VisibleEntry(entry: entry, excluded: excluded.contains(key), change: change)
        }
        let removed = previous.filter { !new.contains([$0.reading, $0.surface]) }.map {
            VisibleEntry(entry: $0, excluded: excluded.contains([$0.reading, $0.surface]), change: "removed")
        }
        return changes + removed
    }
    func validated(_ snapshot: AgentDictionarySnapshot) -> [String: Any] {
        ["api_version": 1, "status": "valid", "source_id": snapshot.source, "revision": snapshot.revision, "entry_count": snapshot.entries.count,
         "quality": snapshot.quality]
    }
    private func expirePending() throws {
        try db.run("UPDATE submissions SET status='expired' WHERE status IN ('ready','needs_review') AND created < unixepoch()-604800")
        try db.run("DELETE FROM entries WHERE submission IN (SELECT id FROM submissions WHERE status='expired')")
    }
    // Server time only. Checking an unchanged source must not consume a revision.
    func recordCheck(_ id: String, accepted: Int) throws -> [String: Any] {
        guard AgentDictionarySnapshot.validSource(id) else { throw DictionaryFailure("invalid_source") }
        return try db.transaction {
            guard let current = try source(id), current.enabled, !current.deleted, current.accepted > 0 else {
                throw DictionaryFailure("not_authorized")
            }
            guard current.accepted == accepted else { throw DictionaryFailure("stale_revision") }
            guard try pending(id).isEmpty else { throw DictionaryFailure("pending_import") }
            try db.run("""
                INSERT INTO source_checks(source,checked) VALUES (?,unixepoch())
                ON CONFLICT(source) DO UPDATE SET checked=excluded.checked
                """, [id])
            var result: [String: Any] = ["source_id": id, "status": "checked"]
            try addCheckDates(id, to: &result)
            return result
        }
    }

    private func addCheckDates(_ id: String, to result: inout [String: Any]) throws {
        let row = try db.run("SELECT checked,updated FROM source_checks WHERE source=?", [id]).first
        let formatter = ISO8601DateFormatter()
        let checked = row.flatMap { Double($0[0]) }.map { Date(timeIntervalSince1970: $0) }
        let updated = row.flatMap { Double($0[1]) }.map { Date(timeIntervalSince1970: $0) }
        result["last_checked_at"] = checked.map(formatter.string(from:)) as Any? ?? NSNull()
        result["last_updated_at"] = updated.map(formatter.string(from:)) as Any? ?? NSNull()
        let next = checked?.addingTimeInterval(7 * 86400)
        result["next_check_at"] = next.map(formatter.string(from:)) as Any? ?? NSNull()
    }

    func status(_ id: String, importID: String? = nil) throws -> [String: Any] {
        try db.transaction { try expirePending() }
        guard AgentDictionarySnapshot.validSource(id) else { throw DictionaryFailure("invalid_source") }
        let current = try source(id)
        let latestSubmitted = try db.run("SELECT COALESCE(MAX(revision),0) FROM submissions WHERE source=?", [id]).first?.first.flatMap(Int.init) ?? 0
        var result: [String: Any] = ["api_version": 1, "source_id": id, "status": current == nil ? "unregistered" : "registered",
                                    "automatic": current?.automatic ?? false, "enabled": current?.enabled ?? false,
                                    "accepted_revision": current?.accepted ?? 0, "active_revision": current?.active ?? 0,
                                    "next_revision": max(current?.accepted ?? 0, latestSubmitted) + 1, "inbox": inbox.path]
        try addCheckDates(id, to: &result)
        result["pending"] = try pending(id).map { ["import_id": $0.id, "revision": $0.revision, "status": $0.status] as [String: Any] }
        if let importID {
            guard let item = try submission(importID), item.source == id else { throw DictionaryFailure("unknown_import") }
            result.merge(try resultFor(item, source: current), uniquingKeysWith: { _, new in new })
        }
        return result
    }
    private func needsReview(_ item: Submission, _ source: Source, diff: [String: Int]) throws -> Bool {
        let oldCount = try revision(source.id, source.active).flatMap { try db.run("SELECT COUNT(*) FROM entries WHERE submission=?", [$0.id]).first?.first }.flatMap(Int.init) ?? 0
        let removesAll = oldCount > 0 && diff["removed"] == oldCount && diff["added"] == 0
        return source.accepted == 0 || !source.automatic || removesAll || item.status == "needs_review"
    }
    private func resultFor(_ item: Submission, source state: Source?) throws -> [String: Any] {
        let diff = try JSONDecoder().decode([String: Int].self, from: Data(item.diff.utf8))
        let review = ["ready", "needs_review"].contains(item.status) ? (try state.map { current in try needsReview(item, current, diff: diff) } ?? true) : false
        var status = item.status
        if status == "applied", state?.active != item.revision { status = "superseded" }
        return ["api_version": 1, "source_id": item.source, "import_id": item.id, "revision": item.revision,
                "status": status, "accepted_revision": state?.accepted ?? 0, "active_revision": state?.active ?? 0,
                "diff": diff, "requires_review": review]
    }
    func preview(_ snapshot: AgentDictionarySnapshot) throws -> [String: Any] {
        let encoded = try AgentDictionarySnapshot.encoded(snapshot)
        let digest = Data(HMAC<SHA256>.authenticationCode(for: Data(encoded.utf8), using: key)).base64EncodedString()
        var result = try db.transaction {
            try expirePending()
            try db.run("INSERT OR IGNORE INTO sources(id) VALUES (?)", [snapshot.source])
            guard let current = try source(snapshot.source), current.enabled, !current.deleted else { throw DictionaryFailure("not_authorized") }
            if let old = try revision(snapshot.source, snapshot.revision) {
                guard old.status != "rejected" else { throw DictionaryFailure("not_authorized") }
                guard old.digest == digest else { throw DictionaryFailure("conflict") }
                if old.status == "applied", current.active == snapshot.revision {
                    var result = try resultFor(old, source: current); result["status"] = "unchanged"; return result
                }
                guard snapshot.revision > current.accepted else { throw DictionaryFailure("stale_revision") }
                if ["ready", "needs_review"].contains(old.status), old.baseAccepted == current.accepted, old.baseActive == current.active {
                    return try resultFor(old, source: current)
                }
                guard ["ready", "needs_review", "expired", "stale_revision"].contains(old.status) else { throw DictionaryFailure("conflict") }
                try db.run("DELETE FROM entries WHERE submission=?", [old.id])
                try db.run("DELETE FROM submissions WHERE id=?", [old.id])
            }
            guard snapshot.revision > current.accepted else { throw DictionaryFailure("stale_revision") }
            let oldEntries = try revision(snapshot.source, current.active).map { try entryRows($0.id) } ?? []
            let old = Dictionary(uniqueKeysWithValues: oldEntries.map { ([$0.reading,$0.surface], $0) })
            let new = Dictionary(uniqueKeysWithValues: snapshot.entries.map { ([$0.reading,$0.surface], $0) })
            let excluded = Set(try db.run("SELECT reading,surface FROM exclusions WHERE source=?", [snapshot.source]))
            let diff = ["added": new.keys.filter { old[$0] == nil }.count,
                        "updated": new.keys.filter { old[$0] != nil && old[$0] != new[$0] }.count,
                        "removed": old.keys.filter { new[$0] == nil }.count,
                        "unchanged": new.keys.filter { old[$0] == new[$0] }.count,
                        "excluded": new.keys.filter { excluded.contains($0) }.count]
            let id = UUID().uuidString.lowercased()
            try db.run("INSERT INTO submissions(id,source,revision,status,digest,base_accepted,base_active,diff) VALUES (?,?,?,'ready',?,?,?,?)",
                       [id, snapshot.source, String(snapshot.revision), digest, String(current.accepted), String(current.active), try AgentDictionarySnapshot.encoded(diff)])
            for entry in snapshot.entries {
                try db.run("INSERT INTO entries VALUES (?,?,?,?)", [id, entry.reading, entry.surface, try AgentDictionarySnapshot.encoded(entry)])
            }
            guard let item = try submission(id) else { throw DictionaryFailure("database_error") }
            return try resultFor(item, source: current)
        }
        result["quality"] = snapshot.quality
        return result
    }
    func apply(_ id: String, manually: Bool = false, automatic: Bool? = nil) throws -> [String: Any] {
        try db.transaction {
            try expirePending()
            guard let item = try submission(id), let current = try source(item.source) else { throw DictionaryFailure("unknown_import") }
            if item.status == "applied", current.active == item.revision {
                var result = try resultFor(item, source: current); result["status"] = "unchanged"; return result
            }
            guard current.enabled, !current.deleted else { throw DictionaryFailure("not_authorized") }
            guard ["ready", "needs_review"].contains(item.status) else { throw DictionaryFailure("expired") }
            guard item.revision > current.accepted, item.baseAccepted == current.accepted, item.baseActive == current.active else { throw DictionaryFailure("stale_revision") }
            let diff = try JSONDecoder().decode([String: Int].self, from: Data(item.diff.utf8))
            if !manually, try needsReview(item, current, diff: diff) {
                try db.run("UPDATE submissions SET status='needs_review' WHERE id=?", [id])
            } else {
                try db.run("UPDATE sources SET previous=active,active=?,accepted=?,automatic=? WHERE id=?",
                           [String(item.revision), String(item.revision), (automatic ?? current.automatic) ? "1" : "0", item.source])
                try db.run("UPDATE submissions SET status='applied' WHERE id=?", [id])
                try db.run("""
                    INSERT INTO source_checks(source,checked,updated) VALUES (?,unixepoch(),unixepoch())
                    ON CONFLICT(source) DO UPDATE SET checked=excluded.checked,updated=excluded.updated
                    """, [item.source])
                // Keep only the current/previous accepted data and discard superseded pending payloads.
                try db.run("UPDATE submissions SET status='expired' WHERE source=? AND id<>? AND status IN ('ready','needs_review')", [item.source, id])
                try db.run("DELETE FROM entries WHERE submission IN (SELECT id FROM submissions WHERE source=? AND revision NOT IN (?,?))",
                           [item.source, String(item.revision), String(current.active)])
            }
            guard let updated = try submission(id) else { throw DictionaryFailure("database_error") }
            return try resultFor(updated, source: source(item.source))
        }
    }
    func setPolicy(_ id: String, enabled: Bool, automatic: Bool) throws {
        try db.run("UPDATE sources SET enabled=?,automatic=?,deleted=CASE WHEN ?=1 THEN 0 ELSE deleted END WHERE id=?",
                   [enabled ? "1" : "0", enabled && automatic ? "1" : "0", enabled ? "1" : "0", id])
    }
    func reject(_ id: String) throws {
        try db.transaction {
            try db.run("UPDATE submissions SET status='rejected' WHERE id=? AND status IN ('ready','needs_review')", [id])
            try db.run("DELETE FROM entries WHERE submission=? AND EXISTS (SELECT 1 FROM submissions WHERE id=? AND status='rejected')", [id, id])
        }
    }
    func rollback(_ id: String) throws {
        try db.transaction {
            guard let current = try source(id), current.active > 0, current.previous >= 0 else { throw DictionaryFailure("no_previous_revision") }
            try db.run("UPDATE sources SET active=previous,previous=-1,automatic=0 WHERE id=?", [id])
            try db.run("UPDATE submissions SET status='expired' WHERE source=? AND status IN ('ready','needs_review')", [id])
            try db.run("DELETE FROM entries WHERE submission IN (SELECT id FROM submissions WHERE source=? AND revision<>?)", [id, String(current.previous)])
        }
    }
    func delete(_ id: String) throws {
        try db.transaction {
            try db.run("UPDATE sources SET active=0,previous=-1,enabled=0,automatic=0,deleted=1 WHERE id=?", [id])
            try db.run("UPDATE submissions SET status='expired' WHERE source=? AND status IN ('ready','needs_review')", [id])
            try db.run("DELETE FROM entries WHERE submission IN (SELECT id FROM submissions WHERE source=?)", [id])
            try db.run("DELETE FROM source_checks WHERE source=?", [id])
            try db.run("DELETE FROM exclusions WHERE source=?", [id])
        }
    }
    func exclude(_ id: String, reading: String, surface: String, excluded: Bool) throws {
        if excluded { try db.run("INSERT OR IGNORE INTO exclusions VALUES (?,?,?)", [id, reading, surface]) }
        else { try db.run("DELETE FROM exclusions WHERE source=? AND reading=? AND surface=?", [id, reading, surface]) }
    }

    static func isRegistered(reading: String, surface: String) -> Bool {
        guard let store = try? AgentDictionaryStore(readOnly: true) else { return false }
        let rows = try? store.db.run("""
            SELECT 1 FROM entries e JOIN submissions i ON i.id=e.submission
            JOIN sources s ON s.id=i.source AND s.active=i.revision AND s.enabled=1 AND s.deleted=0
            WHERE e.reading=?1 AND e.surface=?2 AND NOT EXISTS (
                SELECT 1 FROM exclusions x WHERE x.source=s.id AND x.reading=e.reading AND x.surface=e.surface
            ) LIMIT 1
            """, [reading, surface])
        return rows?.isEmpty == false
    }

    struct Ranking {
        let candidates: [String]
        let hasPreference: Bool
        let registered: Set<String>
    }
    static func rank(reading: String, context: String, ordinary: [String], learned: Bool) -> Ranking {
        let unchanged = Ranking(candidates: ordinary, hasPreference: learned, registered: [])
        guard !reading.isEmpty, let directory = try? directory(),
              FileManager.default.fileExists(atPath: directory.appendingPathComponent("dictionary.sqlite3").path),
              let store = try? AgentDictionaryStore(readOnly: true) else { return unchanged }
        let long = CandidateHistory.contextKey8(context, using: store.key)
        let short = CandidateHistory.contextKey3(context, using: store.key)
        // Aggregate the matching reading in SQLite. Only the twenty highest
        // ranked candidates and the unique-context decision cross into Swift.
        let rows = try? store.db.run("""
            WITH source_scores AS (
                SELECT e.surface, json_extract(e.data, '$.count') AS uses,
                    COALESCE(json_extract(e.data, '$.lastSeen'), '') AS seen,
                    COALESCE((SELECT SUM(json_extract(c.value, '$.count'))
                              FROM json_each(e.data, '$.contexts') c
                              WHERE ?2<>'' AND json_extract(c.value, '$.long')=?2),0) AS exact,
                    COALESCE((SELECT SUM(json_extract(c.value, '$.count'))
                              FROM json_each(e.data, '$.contexts') c
                              WHERE ?3<>'' AND json_extract(c.value, '$.short')=?3),0) AS short
                FROM entries e JOIN submissions i ON i.id=e.submission
                JOIN sources s ON s.id=i.source AND s.active=i.revision AND s.enabled=1 AND s.deleted=0
                WHERE e.reading=?1 AND NOT EXISTS (
                    SELECT 1 FROM exclusions x WHERE x.source=s.id AND x.reading=e.reading AND x.surface=e.surface
                )
            ), scores AS (
                SELECT surface, MAX(uses) AS uses, MAX(seen) AS seen,
                    MAX(exact) AS exact, MAX(short) AS short
                FROM source_scores GROUP BY surface
            )
            SELECT surface,
                SUM(CASE WHEN exact>=2 THEN 1 ELSE 0 END) OVER (),
                SUM(CASE WHEN short>=2 THEN 1 ELSE 0 END) OVER (),
                MAX(CASE WHEN exact>=2 THEN surface END) OVER (),
                MAX(CASE WHEN short>=2 THEN surface END) OVER ()
            FROM scores
            ORDER BY exact DESC, short DESC, uses DESC, seen DESC, surface
            LIMIT 20
            """, [reading, long, short])
        guard let rows, let first = rows.first else { return unchanged }
        var preferred: String?
        if !learned, ordinary.count <= 1 {
            if first[1] == "1" { preferred = first[3] }
            else if first[1] == "0", first[2] == "1" { preferred = first[4] }
        }
        var seen = Set<String>()
        let ranked = rows.map { $0[0] }
        let combined = (preferred.map { [$0] } ?? []) + ordinary + ranked
        return Ranking(candidates: combined.filter { seen.insert($0).inserted }, hasPreference: learned || preferred != nil,
                       registered: Set(ranked))
    }

}
