import CoreML
import Foundation

// Unigram tokenization for the selected, versioned decision model's vocabulary.
// The compact trie is built from the original tokenizer by tools/build_typo_tokenizer.py.
struct TypoTokenizer {
    struct Token: Equatable {
        let id: Int32
        let start: Int
        let end: Int
    }

    private let data: Data
    private let nodeCount: Int
    private let unknownScore: Double
    private static let headerSize = 24
    private static let nodeSize = 20
    private static let edgeSize = 5

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= Self.headerSize,
              data.prefix(8) == Data("SKUNI001".utf8) else { return nil }
        let counts = data.withUnsafeBytes { bytes in
            (Int(bytes.loadUnaligned(fromByteOffset: 8, as: UInt32.self)),
             Int(bytes.loadUnaligned(fromByteOffset: 12, as: UInt32.self)),
             bytes.loadUnaligned(fromByteOffset: 16, as: Double.self))
        }
        guard counts.0 > 0, counts.1 == counts.0 - 1,
              Self.headerSize + counts.0 * Self.nodeSize + counts.1 * Self.edgeSize == data.count else { return nil }
        self.data = data
        nodeCount = counts.0
        unknownScore = counts.2
    }

    func encode(_ text: String, byteOffset: Int32 = 15, addBoundaries: Bool = true) -> [Token]? {
        // Added special tokens use a separate matching rule in the original tokenizer.
        // Preserve the existing candidate order if such text is encountered.
        if addBoundaries, text.contains("<") || text.contains("▁") { return nil }
        let scalars = Array(text.unicodeScalars)
        var bytes: [UInt8] = []
        var boundaries = [0]
        var offsets = [0: 0]
        for (index, scalar) in scalars.enumerated() {
            bytes.append(contentsOf: String(scalar == " " ? "▁" : scalar).utf8)
            boundaries.append(bytes.count)
            offsets[bytes.count] = index + 1
        }
        let end = bytes.count
        var scores = Array(repeating: -Double.infinity, count: end + 1)
        var previous = Array(repeating: -1, count: end + 1)
        var identifiers = Array(repeating: Int32(-1), count: end + 1)
        scores[0] = 0
        let edgeBase = Self.headerSize + nodeCount * Self.nodeSize
        data.withUnsafeBytes { storage in
            func child(_ node: Int, _ byte: UInt8) -> Int? {
                let nodeOffset = Self.headerSize + node * Self.nodeSize
                let first = Int(storage.loadUnaligned(fromByteOffset: nodeOffset, as: UInt32.self))
                let count = Int(storage.loadUnaligned(fromByteOffset: nodeOffset + 4, as: UInt32.self))
                var low = first, high = first + count
                while low < high {
                    let middle = (low + high) / 2
                    let position = edgeBase + middle * Self.edgeSize
                    let value = storage.load(fromByteOffset: position, as: UInt8.self)
                    if value < byte { low = middle + 1 }
                    else if value > byte { high = middle }
                    else { return Int(storage.loadUnaligned(fromByteOffset: position + 1, as: UInt32.self)) }
                }
                return nil
            }
            func accept(_ start: Int, _ finish: Int, _ identifier: Int32, _ score: Double) {
                let total = scores[start] + score
                if total > scores[finish] {
                    scores[finish] = total
                    previous[finish] = start
                    identifiers[finish] = identifier
                }
            }
            for (scalarIndex, start) in boundaries.dropLast().enumerated() where scores[start].isFinite {
                var node = 0
                var single = false
                let next = boundaries[scalarIndex + 1]
                for position in start..<end {
                    guard let found = child(node, bytes[position]) else { break }
                    node = found
                    let finish = position + 1
                    guard offsets[finish] != nil else { continue }
                    let offset = Self.headerSize + node * Self.nodeSize
                    let identifier = storage.loadUnaligned(fromByteOffset: offset + 8, as: Int32.self)
                    if identifier >= 0 {
                        let score = storage.loadUnaligned(fromByteOffset: offset + 12, as: Double.self)
                        accept(start, finish, identifier, score)
                        if finish == next { single = true }
                    }
                }
                if !single { accept(start, next, 0, unknownScore) }
            }
        }
        var reversed: [Token] = addBoundaries ? [Token(id: 2, start: 0, end: 0)] : []
        var position = end
        while position > 0 {
            var start = previous[position]
            let identifier = identifiers[position]
            // The original Unigram tokenizer merges adjacent unknown scalars before
            // emitting byte fallback tokens, giving all bytes the same source span.
            if identifier == 0 {
                while start > 0, identifiers[start] == 0 { start = previous[start] }
            }
            guard start >= 0, let a = offsets[start], let b = offsets[position] else { return nil }
            if identifier == 0 {
                for byte in bytes[start..<position].reversed() {
                    reversed.append(Token(id: byteOffset + Int32(byte), start: a, end: b))
                }
            } else {
                reversed.append(Token(id: identifier, start: a, end: b))
            }
            position = start
        }
        if addBoundaries { reversed.append(Token(id: 1, start: 0, end: 0)) }
        return Array(reversed.reversed())
    }
}

final class TypoDecision {
    private let tokenizer: TypoTokenizer
    private let model: MLModel
    private static let threshold = 0.3
    private static let margin = 0.3

    private static let shared: TypoDecision? = {
        guard let tokenizer = Bundle.main.url(forResource: "tokenizer", withExtension: "bin", subdirectory: "typo-decision"),
              let model = Bundle.main.url(forResource: "student", withExtension: "mlmodelc", subdirectory: "typo-decision") else { return nil }
        return try? TypoDecision(tokenizerURL: tokenizer, modelURL: model)
    }()

    init(tokenizerURL: URL, modelURL: URL) throws {
        guard let tokenizer = TypoTokenizer(url: tokenizerURL) else { throw CocoaError(.fileReadCorruptFile) }
        self.tokenizer = tokenizer
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        model = try MLModel(contentsOf: modelURL, configuration: configuration)
    }

    static func prepare() { _ = shared }

    static func preferred(context: String, original: String, pool: CorrectionPool, hasLearnedPreference: Bool = false) -> [String] {
        guard !pool.groups.isEmpty else { return [] }
        return (try? shared?.preferred(context: context, original: original, pool: pool,
                                      hasLearnedPreference: hasLearnedPreference)) ?? []
    }

    func preferred(context: String, original: String, pool: CorrectionPool, hasLearnedPreference: Bool = false) throws -> [String] {
        // This only prioritizes spelling suggestions within the correction list.
        // Skip inference when a learned preference or an exact spelling already fits.
        guard !hasLearnedPreference, !pool.normalSpellings.contains(original) else { return [] }
        let groups = Array(pool.groups.prefix(30))
        let words = [original] + groups.compactMap { $0.words.first }
        guard words.count == groups.count + 1,
              let scores = try errors(context: context, candidates: words),
              let originalScore = scores.first, originalScore >= Self.threshold else { return [] }
        let alternatives = scores.dropFirst().enumerated()
        guard let selected = alternatives.min(by: { $0.element < $1.element }),
              originalScore - selected.element >= Self.margin else { return [] }
        return Array(groups[selected.offset].words.prefix(3))
    }

    func errors(context: String, candidates: [String]) throws -> [Double]? {
        let tokens = candidates.compactMap { tokenizer.encode(context + $0) }
        guard tokens.count == candidates.count, (1...31).contains(tokens.count),
              let length = tokens.map(\.count).max(), (2...64).contains(length) else { return nil }
        let shape = [NSNumber(value: tokens.count), NSNumber(value: length)]
        let ids = try MLMultiArray(shape: shape, dataType: .int32)
        let mask = try MLMultiArray(shape: shape, dataType: .int32)
        let idBuffer = ids.dataPointer.bindMemory(to: Int32.self, capacity: ids.count)
        let maskBuffer = mask.dataPointer.bindMemory(to: Int32.self, capacity: mask.count)
        for (row, sequence) in tokens.enumerated() {
            for index in 0..<length {
                idBuffer[row * length + index] = index < sequence.count ? sequence[index].id : 3
                maskBuffer[row * length + index] = index < sequence.count ? 1 : 0
            }
        }
        let features = try MLDictionaryFeatureProvider(dictionary: ["ids": ids, "mask": mask])
        let output = try model.prediction(from: features)
        guard let name = model.modelDescription.outputDescriptionsByName.keys.first,
              let logits = output.featureValue(for: name)?.multiArrayValue,
              logits.shape.map(\.intValue) == [tokens.count, length, 9] else { return nil }
        let contextLength = context.unicodeScalars.count
        var errors: [Double] = []
        for (row, sequence) in tokens.enumerated() {
            var maximum: Double? = nil
            for (index, token) in sequence.enumerated() where token.start < token.end && token.end > contextLength {
                let values = (0..<9).map { label in
                    logits[[NSNumber(value: row), NSNumber(value: index), NSNumber(value: label)]].doubleValue
                }
                guard let maxLogit = values.max(), maxLogit.isFinite else { return nil }
                let expValues = values.map { exp($0 - maxLogit) }
                maximum = max(maximum ?? 0, 1 - expValues[0] / expValues.reduce(0,+))
            }
            guard let maximum, maximum.isFinite else { return nil }
            errors.append(maximum)
        }
        return errors
    }
}
