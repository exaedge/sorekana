import Darwin
import Foundation

enum ConversionError: Error {
    case invalidSettings
    case unavailable
    case invalidCandidate
}

struct LocalConversion {
    static let primaryQueue = DispatchQueue(label: "Local-IME.primary", qos: .userInitiated)
    static let alternativesQueue = DispatchQueue(label: "Local-IME.alternatives", qos: .utility)
    // Accessed only on primaryQueue.
    private static var worker: Worker?
    static let defaultModel = NativeConversion.modelID
    private static var nativePrimary: NativeConversion?
    private static var nativeAlternatives: NativeConversion?
    private static let modelFiles = [
        (id: "kanakanji-edge-33m", filename: "kanakanji-edge-33m-Q8_0.gguf"),
        (id: "jinen-v2-small", filename: "jinen-v2-small-Q5_K_M.gguf"),
        (id: "jinen-v2-xsmall", filename: "jinen-v2-xsmall-Q5_K_M.gguf"),
    ]
    #if COREML_ONLY
    static let models = [defaultModel]
    #else
    static let models = [defaultModel] + modelFiles.map(\.id)
    #endif

    struct PrimaryResult {
        let text: String
        fileprivate let resources: Resources?
        fileprivate let native: NativeConversion.Prepared?
        fileprivate var alternateNative: NativeConversion.Prepared? = nil
    }

    fileprivate struct Resources: Equatable {
        let python: String
        let script: URL
        let runner: URL
        let weights: URL
        let model: String

        func process(mode: String) -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: python)
            // Keep Python bytecode caches out of the signed app bundle.
            process.arguments = ["-I", "-B", "-X", "utf8", script.path, "--language", "ja", "--model", model,
                                 "--ime-mode", mode, "--runner", runner.path, "--weights", weights.path]
            process.standardError = FileHandle.nullDevice
            return process
        }
    }

    private final class Worker {
        let resources: Resources
        let process: Process
        private let input = Pipe()
        private let output = Pipe()

        init(resources: Resources) throws {
            self.resources = resources
            process = resources.process(mode: "worker")
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                throw ConversionError.unavailable
            }
            process.standardInput = input
            process.standardOutput = output
            try process.run()
        }

        deinit {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }

        func response(to payload: Data) throws -> String {
            try input.fileHandleForWriting.write(contentsOf: payload)
            let descriptor = output.fileHandleForReading.fileDescriptor
            var line = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while line.count < buffer.count {
                let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { break }
                line.append(contentsOf: buffer.prefix(count))
                if line.last == 0x0A, let result = String(data: line.dropLast(), encoding: .utf8) {
                    return result
                }
            }
            throw ConversionError.unavailable
        }
    }

    static func preparePrimary() {
        dispatchPrecondition(condition: .onQueue(primaryQueue))
        if (try? selectedModel()) == defaultModel {
            _ = try? nativeEngine(alternatives: false)
            worker = nil
        } else {
            nativePrimary = nil
            _ = try? activeWorker()
        }
    }

    static func primary(for request: ConversionRequest) throws -> (primary: PrimaryResult, alternate: String?) {
        var primary = try Self.primary(for: request.modelReading, context: request.context)
        guard let reading = request.alternateModelReading,
              let alternate = try? Self.primary(for: reading, context: request.context),
              alternate.resources == primary.resources else { return (primary, nil) }
        primary.alternateNative = alternate.native
        return (primary, alternate.text)
    }

    static func primary(for reading: String, context: String = "") throws -> PrimaryResult {
        dispatchPrecondition(condition: .onQueue(primaryQueue))
        if try selectedModel() == defaultModel {
            worker = nil
            let engine = try nativeEngine(alternatives: false)
            let prepared = try engine.prepare(reading: reading, context: context)
            guard let first = try engine.candidates(prepared, width: 1).first else { throw ConversionError.invalidCandidate }
            return PrimaryResult(text: first, resources: nil, native: prepared)
        }
        nativePrimary = nil
        let payload = try inputPayload(reading, context: context)
        let worker: Worker
        let result: String
        do {
            worker = try activeWorker()
            result = try worker.response(to: payload)
        } catch {
            self.worker = nil
            throw error
        }
        guard !result.isEmpty, !result.contains(where: \.isNewline) else {
            throw ConversionError.invalidCandidate
        }
        return PrimaryResult(text: result, resources: worker.resources, native: nil)
    }

    static func liveResult(_ reading: String, context: String, token: DispatchWorkItem,
                           isRegistered: (String, String) -> Bool = { _, _ in false }) throws -> String {
        dispatchPrecondition(condition: .onQueue(primaryQueue))
        guard try selectedModel() == defaultModel else { throw ConversionError.unavailable }
        guard !token.isCancelled else { throw CancellationError() }
        let request = ConversionRequest(prefix: "", reading: reading, context: context)
        let ranking = CandidateHistory.rankedConversion(for: request, primary: reading,
                                                         isRegistered: isRegistered)
        if ranking.hasLearnedPreference, let preferred = ranking.candidates.first { return preferred }
        // Short readings can reuse history without starting an extra model pass.
        guard reading.count >= 4 else { throw ConversionError.unavailable }
        let engine = try nativeEngine(alternatives: false)
        if token.isCancelled { throw CancellationError() }
        let input = try engine.prepare(reading: reading, context: context)
        guard let text = try engine.candidates(input, width: 1, cancelled: { token.isCancelled }).first
        else { throw ConversionError.invalidCandidate }
        return ConversionRequest.quantityPredicate(reading: reading, model: text) ?? text
    }

    private static func nativeEngine(alternatives: Bool) throws -> NativeConversion {
        if alternatives, let nativeAlternatives { return nativeAlternatives }
        if !alternatives, let nativePrimary { return nativePrimary }
        guard let directory = NativeConversion.bundledDirectory else { throw ConversionError.unavailable }
        let engine = try NativeConversion(directory: directory, alternativesOnly: alternatives)
        if alternatives { nativeAlternatives = engine } else { nativePrimary = engine }
        return engine
    }

    private static func selectedModel() throws -> String {
        #if COREML_ONLY
        return defaultModel
        #else
        return try settingsSnapshot()["Model"] ?? defaultModel
        #endif
    }

    private static func activeWorker() throws -> Worker {
        let resources = try loadResources()
        if let worker, worker.resources == resources, worker.process.isRunning { return worker }
        worker = nil
        let next = try Worker(resources: resources)
        worker = next
        return next
    }

    // User input travels through anonymous pipes. The process's diagnostics are discarded.
    static func alternatives(for reading: String, context: String = "", after primary: PrimaryResult) throws -> [String] {
        try groupedAlternatives(for: reading, context: context, after: primary).words
    }

    static func groupedAlternatives(for reading: String, context: String, after primary: PrimaryResult) throws
        -> (words: [String], dictionary: Set<String>) {
        if let prepared = primary.native {
            let engine = try nativeEngine(alternatives: true)
            let generated = try engine.candidates(prepared, width: 10)
            var seen = Set<String>()
            let words = ([primary.text] + generated).filter { seen.insert($0).inserted }
            let additions = NativeConversion.dictionaryAdditions(reading: prepared.reading, existing: words)
            return (words + additions, Set(additions))
        }
        nativeAlternatives = nil
        guard let resources = primary.resources else { throw ConversionError.unavailable }
        let payload = try inputPayload(reading, context: context)
        let input = Pipe()
        let output = Pipe()
        try input.fileHandleForWriting.write(contentsOf: payload)
        try input.fileHandleForWriting.close()
        defer { try? input.fileHandleForReading.close() }

        let process = resources.process(mode: "alternatives")
        process.standardInput = input.fileHandleForReading
        process.standardOutput = output
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let text = String(data: bytes, encoding: .utf8) else {
            throw ConversionError.unavailable
        }
        let candidates = text.split(separator: "\n").map(String.init)
        guard candidates.allSatisfy({ !$0.contains(where: \.isNewline) }) else {
            throw ConversionError.invalidCandidate
        }
        return (candidates, [])
    }

    static func alternateAlternatives(after primary: PrimaryResult) throws -> [String] {
        guard let prepared = primary.alternateNative else { return [] }
        let engine = try nativeEngine(alternatives: true)
        let words = try engine.candidates(prepared, width: 10)
        return words + NativeConversion.dictionaryAdditions(reading: prepared.reading, existing: words)
    }

    // Used by the standalone dictionary MCP process. This bypasses composition,
    // typo correction and both personalized ranking paths.
    static func standardCandidates(for reading: String, context: String) throws -> (model: String, candidates: [String]) {
        let primary = try primaryQueue.sync { try Self.primary(for: reading, context: context) }
        let extra = try alternativesQueue.sync { try alternatives(for: reading, context: context, after: primary) }
        var seen: Set<String> = []
        return (primary.resources?.model ?? defaultModel, ([primary.text] + extra).filter { seen.insert($0).inserted })
    }

    static func releaseStandardEvaluationResources() {
        primaryQueue.sync { nativePrimary = nil; worker = nil }
        alternativesQueue.sync { nativeAlternatives = nil }
    }

    private struct RequestPayload: Encodable {
        let reading: String
        let context: String
    }

    private static func inputPayload(_ reading: String, context: String) throws -> Data {
        guard (1...128).contains(reading.count), !reading.contains(where: \.isNewline) else {
            throw ConversionError.invalidCandidate
        }
        var payload = Data([0x09])
        payload.append(try JSONEncoder().encode(RequestPayload(reading: reading, context: context)))
        payload.append(0x0A)
        return payload
    }

    private static func loadResources() throws -> Resources {
        let assets = try assetDirectory()
        let settings = try loadSettings(from: assets)
        let localRunner = assets.appendingPathComponent("runtime/llama-completion")
        let runner = FileManager.default.isExecutableFile(atPath: localRunner.path)
            ? localRunner
            : bundledAsset("runtime/llama-completion") ?? localRunner
        let weights = modelURL(settings.weights, in: assets)
        let fileManager = FileManager.default
        guard let script = Bundle.main.url(forResource: "ime", withExtension: "py"),
              fileManager.isExecutableFile(atPath: settings.python),
              fileManager.isExecutableFile(atPath: runner.path),
              fileManager.isReadableFile(atPath: weights.path) else {
            throw ConversionError.unavailable
        }
        return Resources(python: settings.python, script: script, runner: runner, weights: weights, model: settings.model)
    }

    private static func bundledAsset(_ path: String) -> URL? {
        Bundle.main.resourceURL?
            .appendingPathComponent("SorekanaRuntime", isDirectory: true)
            .appendingPathComponent(path)
    }

    private static func modelURL(_ filename: String, in assets: URL) -> URL {
        let path = "models/\(filename)"
        let local = assets.appendingPathComponent(path)
        return FileManager.default.isReadableFile(atPath: local.path) ? local : bundledAsset(path) ?? local
    }

    static func assetDirectory() throws -> URL {
        if let path = ProcessInfo.processInfo.environment["LOCAL_IME_ASSETS"] {
            guard path.hasPrefix("/") else { throw ConversionError.invalidSettings }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("Local-IME", isDirectory: true)
    }

    static func typingPreferences() -> (NumberWidth, PunctuationPreferences) {
        let settings = (try? settingsSnapshot()) ?? [:]
        let numberWidth = settings["NumberWidth"].flatMap(NumberWidth.init(rawValue:)) ?? .halfwidth
        let period = settings["PeriodStyle"].flatMap(PunctuationStyle.init(rawValue:)) ?? .japanese
        let comma = settings["CommaStyle"].flatMap(PunctuationStyle.init(rawValue:)) ?? .japanese
        return (numberWidth, PunctuationPreferences(period: period, comma: comma))
    }

    static func settingsSnapshot() throws -> [String: String] {
        try readSettings(from: assetDirectory())
    }

    static func saveSettings(_ changes: [String: String]) throws {
        let assets = try assetDirectory()
        var settings = try readSettings(from: assets)
        if let model = changes["Model"], model != (settings["Model"] ?? defaultModel) {
            if model == defaultModel {
                guard let directory = NativeConversion.bundledDirectory,
                      FileManager.default.isReadableFile(atPath: directory.appendingPathComponent("encoder-int8.mlmodelc").path),
                      FileManager.default.isReadableFile(atPath: directory.appendingPathComponent("decoder-int8.mlmodelc").path) else {
                    throw ConversionError.unavailable
                }
            } else {
                let weights = try weightsForModel(model)
                guard FileManager.default.isReadableFile(atPath: modelURL(weights, in: assets).path) else {
                    throw ConversionError.unavailable
                }
            }
        }
        settings.merge(changes) { _, updated in updated }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        let data = try encoder.encode(settings)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try data.write(to: assets.appendingPathComponent("settings.plist"), options: .atomic)
    }

    private static func readSettings(from assets: URL) throws -> [String: String] {
        let url = assets.appendingPathComponent("settings.plist")
        do {
            let data = try Data(contentsOf: url)
            return try PropertyListDecoder().decode([String: String].self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return [:]
        }
    }

    private static func loadSettings(from assets: URL) throws -> (python: String, model: String, weights: String) {
        let settings = try readSettings(from: assets)
        let bundledPython = bundledAsset("python/bin/python3")?.path
        let defaultPython = bundledPython.flatMap {
            FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil
        } ?? "/usr/bin/python3"
        let python = settings["PythonExecutable"] ?? defaultPython
        let model = settings["Model"] ?? defaultModel
        guard python.hasPrefix("/") else { throw ConversionError.invalidSettings }
        return (python, model, try weightsForModel(model))
    }

    private static func weightsForModel(_ model: String) throws -> String {
        guard let file = modelFiles.first(where: { $0.id == model }) else {
            throw ConversionError.invalidSettings
        }
        return file.filename
    }
}

// Main-thread preedit state. Never feed a provisional spelling back into the raw composition.
final class LiveConversion {
    private let isRegistered: (String, String) -> Bool

    init(isRegistered: @escaping (String, String) -> Bool = { _, _ in false }) {
        self.isRegistered = isRegistered
    }

    private var pending: DispatchWorkItem?
    private var token: DispatchWorkItem?
    private var latest = ""
    private var left: String?
    private var render: ((String) -> Void)?
    private var running = false
    private var inFlight = ""
    private var lastKey: TimeInterval?
    private var idleMilliseconds = 20
    var hasPreview: Bool { !source.isEmpty }
    private var source = ""
    private var preview = ""
    // Only retain presentations for the current edit. A decode can overtake
    // a Return event while the input method is waiting on the main queue.
    private var presentations: [(time: TimeInterval, text: String)] = []

    func didDisplay(_ text: String, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !latest.isEmpty, presentations.last?.text != text else { return }
        presentations.append((time, text))
    }

    private var prefix = ""
    private var converted = ""

    private func cancelPendingConversion() {
        pending?.cancel()
        token?.cancel()
        pending = nil
        token = nil
        running = false
        inFlight = ""
    }

    func reset() {
        cancelPendingConversion()
        idleMilliseconds = 20
        lastKey = nil
        left = nil
        latest = ""
        presentations.removeAll()
        render = nil
        source = ""
        preview = ""
        prefix = ""
        converted = ""
    }

    // Prefer the text sent to the client over an unpublished decoder result.
    func committing(_ raw: String, finalized: String, enterTime: TimeInterval? = nil) -> String {
        // A pending roman n still needs the standard n → ん finalization.
        if raw == latest, raw == finalized, let last = presentations.last {
            if let enterTime, enterTime > 0 {
                return presentations.last(where: { $0.time <= enterTime })?.text ?? presentations[0].text
            }
            return last.text
        }
        guard hasPreview, raw.hasPrefix(source), finalized.hasPrefix(source) else { return finalized }
        return preview + finalized.dropFirst(source.count)
    }

    func confirmedChoice(reading: String, text: String) -> CandidateSelection? {
        guard let left, reading == latest, !presentations.isEmpty, prefix.isEmpty else { return nil }
        let request = ConversionRequest(prefix: "", reading: reading, context: left)
        let registered: Set<String> = CandidateHistory.isLatinName(text) &&
            isRegistered(reading, text) ? [text] : []
        guard let candidate = CandidateHistory.candidate(text, for: request, reading: reading,
                                                         registered: registered) else { return nil }
        return CandidateSelection(candidate: candidate, context: left)
    }

    func exact(_ raw: String) -> String? {
        source == raw && !preview.isEmpty ? preview : nil
    }

    func update(_ raw: String, context: () -> String? = { "" }, display: @escaping (String) -> Void) -> String {
        // A pending consonant (e.g. "k" -> "か") is not part of the stable reading.
        if !raw.hasPrefix(source) || (running && !raw.hasPrefix(inFlight)) { reset() }
        if left == nil { left = context().map { String($0.suffix(64)) } }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastKey {
            // A fixed short timeout starves drafts at normal human typing speeds.
            idleMilliseconds = min(100, max(16, Int((now - lastKey) * 1300)))
        }
        lastKey = now
        if latest != raw { presentations.removeAll() }
        latest = raw
        render = display
        if prefix.isEmpty, let left, let preferred = CandidateHistory.livePreference(raw, context: left) {
            cancelPendingConversion()
            source = raw
            preview = preferred
            return preferred
        }
        let visible = preview + raw.dropFirst(source.count)
        if running {
            // Keep complete sentences. Stop obsolete drafts at a decoder step on idle.
            if !Self.isBoundary(String(inFlight.dropFirst(prefix.count))) && raw != inFlight {
                pending?.cancel()
                let id = token
                let idle = DispatchWorkItem { [weak self] in
                    guard let self, self.running, self.token === id else { return }
                    self.token?.cancel()
                }
                pending = idle
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(idleMilliseconds), execute: idle)
            }
            return visible
        }
        schedule()
        return visible
    }

    private static func isBoundary(_ part: String) -> Bool {
        part.hasSuffix("。") || (part.hasSuffix("、") && part.count >= 22) || part.count >= 64
    }

    private func schedule() {
        pending?.cancel()
        let reading = String(latest.prefix { ("ぁ"..."ゖ").contains($0) || "ー、。・".contains($0) })
        guard !reading.isEmpty, reading != source, reading.hasPrefix(prefix) else { return }
        let rest = reading.dropFirst(prefix.count)
        // Reuse complete sentences and long clauses. Keep short clauses together for disambiguation.
        var part = ""
        for c in rest {
            part.append(c)
            if Self.isBoundary(part) { break }
        }
        let chunk = part
        guard !chunk.isEmpty else { return }
        let stable = Self.isBoundary(chunk)
        let left = self.left ?? ""
        let context = prefix.isEmpty ? left : (prefix.hasSuffix("。") ? "" : String((left + converted).suffix(48)))
        let key = prefix + chunk
        let before = converted
        let current = DispatchWorkItem {}
        token = current
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.token === current else { return }
            self.pending = nil
            self.running = true
            self.inFlight = key
            LocalConversion.primaryQueue.async { [weak self, isRegistered] in
                let text = try? LocalConversion.liveResult(chunk, context: context, token: current, isRegistered: isRegistered)
                DispatchQueue.main.async {
                    guard let self, self.token === current else { return }
                    self.running = false
                    if let text, !current.isCancelled, self.latest.hasPrefix(key) {
                        if stable {
                            self.prefix = key
                            self.converted = before + text
                        }
                        self.source = key
                        self.preview = before + text
                        self.render?(self.preview + self.latest.dropFirst(key.count))
                    }
                    // An unconvertible suffix stays visible as typed. Retry only on new input.
                    if self.latest != reading || (text != nil && key != reading) { self.schedule() }
                }
            }
        }
        pending = work
        // Start a sentence as soon as it closes. Otherwise let fast keystrokes coalesce.
        let delay = stable || reading.count - source.count >= 10 ? 0 : 16
        if delay == 0 { DispatchQueue.main.async(execute: work) }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work) }
    }
}
