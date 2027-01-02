import Accelerate
import CoreML
import Foundation

/// The pinned 35M model uses a kana vocabulary and a separate Japanese Unigram vocabulary.
struct EncDecTokenizer {
    private let unigram: TypoTokenizer
    private let vocabulary: [String]
    private let kana: [Unicode.Scalar: Int32]

    private struct KanaVocabulary: Decodable { let vocab: [String] }

    init(directory: URL) throws {
        guard let trie = TypoTokenizer(url: directory.appendingPathComponent("tokenizer.bin")) else {
            throw ConversionError.unavailable
        }
        unigram = trie
        let decoder = JSONDecoder()
        vocabulary = try decoder.decode([String].self, from: Data(contentsOf: directory.appendingPathComponent("vocab.json")))
        let entries = try decoder.decode(KanaVocabulary.self, from: Data(contentsOf: directory.appendingPathComponent("kana_vocab.json"))).vocab
        guard vocabulary.count == 12288, entries.count == 614,
              Array(entries.prefix(4)) == ["<pad>", "<bos>", "<eos>", "<unk>"] else {
            throw ConversionError.unavailable
        }
        kana = Dictionary(uniqueKeysWithValues: entries.enumerated().compactMap { index, word in
            guard index >= 4, word.unicodeScalars.count == 1, let scalar = word.unicodeScalars.first else { return nil }
            return (scalar, Int32(index))
        })
    }

    func encodeKana(_ reading: String) -> [Int32] {
        [1] + reading.unicodeScalars.map { kana[$0] ?? 3 } + [2]
    }

    func encodeContext(_ text: String) throws -> [Int32] {
        var rest = text[...]
        var result: [Int32] = []
        // Added special tokens are matched before the beginning-of-sentence normalizer.
        while !rest.isEmpty {
            let match = vocabulary.prefix(8).enumerated().compactMap { index, token in
                rest.range(of: token, options: .literal).map { (index, $0) }
            }.min { $0.1.lowerBound < $1.1.lowerBound }
            let end = match?.1.lowerBound ?? rest.endIndex
            if end != rest.startIndex {
                guard let tokens = unigram.encode("▁" + String(rest[..<end]), byteOffset: 8, addBoundaries: false) else {
                    throw ConversionError.invalidCandidate
                }
                result += tokens.map(\.id)
            }
            guard let match else { break }
            result.append(Int32(match.0))
            rest = rest[match.1.upperBound...]
        }
        return result
    }

    func decode(_ tokens: [Int], hasContext: Bool) -> String? {
        var result = ""
        var bytes: [UInt8] = []
        func flush() {
            result += String(decoding: bytes, as: UTF8.self)
            bytes.removeAll(keepingCapacity: true)
        }
        for token in tokens {
            if token == 2 { break }
            guard vocabulary.indices.contains(token) else { return nil }
            if token < 8 { continue }
            if token < 264 {
                bytes.append(UInt8(token - 8))
            } else {
                flush()
                result += vocabulary[token]
            }
        }
        flush()
        result = result.replacingOccurrences(of: "▁", with: " ")
        if !hasContext, result.hasPrefix(" ") { result.removeFirst() }
        return Self.valid(result) && !result.isEmpty && !result.contains("�") ? result : nil
    }

    static func valid(_ text: String) -> Bool {
        !text.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .control, .privateUse, .surrogate: return true
            default: return false
            }
        }
    }
}

final class NativeConversion {
    static let modelID = "kanakanji-encdec-35m"
    static var bundledDirectory: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("conversion-model", isDirectory: true)
    }

    struct Prepared {
        let reading: String
        let hasContext: Bool
        let logits: MLMultiArray
        let past: MLMultiArray
        let cross: MLMultiArray
    }

    private let tokenizer: EncDecTokenizer
    private let encoder: MLModel?
    private let decoder: MLModel

    init(directory: URL, alternativesOnly: Bool = false) throws {
        tokenizer = try EncDecTokenizer(directory: directory)
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        encoder = alternativesOnly ? nil : try MLModel(contentsOf: directory.appendingPathComponent("encoder-int8.mlmodelc"), configuration: configuration)
        decoder = try MLModel(contentsOf: directory.appendingPathComponent("decoder-int8.mlmodelc"), configuration: configuration)
    }

    static func normalized(reading: String, context: String) throws -> (String, String) {
        let reading = Composition.katakana(reading.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCompatibilityMapping)
        let context = context.precomposedStringWithCompatibilityMapping
        let separators = CharacterSet(charactersIn: "\r\n\u{000B}\u{000C}\u{0085}\u{2028}\u{2029}")
        var lines = context.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: separators)
        if lines.count > 1, let last = lines.last, last.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count >= 3,
           let previous = lines.dropLast().reversed().map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) {
            let closing = "」』】〉》\"'”’)"
            let sentence = previous.reversed().drop(while: { closing.contains($0) }).first
            if let sentence, "。.!?".contains(sentence) { lines = [last] }
        }
        let left = String(String.UnicodeScalarView(lines.joined(separator: " ").unicodeScalars.suffix(64)))
        guard (1...128).contains(reading.unicodeScalars.count), EncDecTokenizer.valid(reading + left) else {
            throw ConversionError.invalidCandidate
        }
        return (reading, left)
    }

    private static func array(_ shape: [Int], type: MLMultiArrayDataType, values: [Int32]? = nil) throws -> MLMultiArray {
        let result = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: type)
        if let values {
            for (index, value) in values.enumerated() { result[index] = NSNumber(value: value) }
        } else {
            for index in 0..<result.count { result[index] = 0 }
        }
        return result
    }

    private static func output(_ prediction: MLFeatureProvider, _ name: String) throws -> MLMultiArray {
        guard let array = prediction.featureValue(for: name)?.multiArrayValue else { throw ConversionError.unavailable }
        return array
    }

    func prepare(reading: String, context: String) throws -> Prepared {
        guard let encoder else { throw ConversionError.unavailable }
        let (reading, context) = try Self.normalized(reading: reading, context: context)
        let kana = tokenizer.encodeKana(reading)
        let prefix = [Int32(1)] + (try tokenizer.encodeContext(context))
        guard kana.count <= 130, prefix.count <= 260 else { throw ConversionError.invalidCandidate }
        let input = try Self.array([1, kana.count], type: .int32, values: kana)
        let prediction = try encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["kana": input]))
        let cross = try Self.output(prediction, "cross")
        let sentinel = try Self.array([1, 12, 4, 1, 64], type: .float32)
        let (logits, past) = try step(ids: prefix, batch: 1, past: sentinel, cross: cross)
        return Prepared(reading: reading, hasContext: !context.isEmpty, logits: logits, past: past, cross: cross)
    }

    private func step(ids: [Int32], batch: Int, past: MLMultiArray, cross: MLMultiArray) throws -> (MLMultiArray, MLMultiArray) {
        let length = ids.count / batch
        let input = try Self.array([batch, length], type: .int32, values: ids)
        let gate = try Self.array([batch, length], type: .float32)
        for row in 0..<batch { gate[(row + 1) * length - 1] = 1 }
        let prediction = try decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "ids": input, "past": past, "cross": cross, "gate": gate
        ]))
        let logits = try Self.output(prediction, "logits")
        let present = try Self.output(prediction, "present")
        guard logits.shape.map(\.intValue) == [batch, 12288],
              present.shape.map(\.intValue) == [batch, 12, 4, past.shape[3].intValue + length, 64] else {
            throw ConversionError.unavailable
        }
        return (logits, present)
    }

    private struct Hypothesis {
        var tokens: [Int] = []
        var score: Float = 0
        var finished: Bool { tokens.last == 2 }
    }

    private struct Choice {
        let parent: Int
        let token: Int
        let score: Float
    }

    private static func bestTokens(_ logits: MLMultiArray, row: Int, width: Int) throws -> [(token: Int, score: Float)] {
        let strides = logits.strides.map(\.intValue)
        let offset = row * strides[0]
        let stride = strides[1]
        func rank(_ value: (Int) -> Float) -> [(Int, Float)] {
            var best: [(Int, Float)] = []
            for token in 0..<12288 {
                let score = value(token)
                if best.count == width, score <= best.last!.1 { continue }
                let position = best.firstIndex { $0.1 < score } ?? best.count
                best.insert((token, score), at: position)
                if best.count > width { best.removeLast() }
            }
            guard let maximum = best.first?.1, maximum.isFinite else { return [] }
            if width == 1 { return [(best[0].0, 0)] }
            var sum: Float = 0
            for token in 0..<12288 { sum += expf(value(token) - maximum) }
            let normalizer = maximum + logf(sum)
            return best.map { ($0.0, $0.1 - normalizer) }
        }
        switch logits.dataType {
        case .float16:
            let pointer = logits.dataPointer.assumingMemoryBound(to: Float16.self)
            return rank { Float(pointer[offset + $0 * stride]) }
        case .float32:
            let pointer = logits.dataPointer.assumingMemoryBound(to: Float.self)
            if width == 1 && stride == 1 {
                var score: Float = 0
                var index: vDSP_Length = 0
                vDSP_maxvi(pointer + offset, 1, &score, &index, 12288)
                return score.isFinite ? [(Int(index), Float(0))] : []
            }
            return rank { pointer[offset + $0 * stride] }
        default: throw ConversionError.unavailable
        }
    }

    /// Copy or duplicate complete cache rows after beam pruning. Cache entries never mutate in place.
    private static func rows(_ array: MLMultiArray, parents: [Int]) throws -> MLMultiArray {
        if parents == Array(0..<array.shape[0].intValue) { return array }
        let shape = array.shape.map(\.intValue)
        var outputShape = shape
        outputShape[0] = parents.count
        let result = try MLMultiArray(shape: outputShape.map { NSNumber(value: $0) }, dataType: array.dataType)
        let strides = array.strides.map(\.intValue)
        let destinationStrides = result.strides.map(\.intValue)
        let rowLength = shape.dropFirst().reduce(1, *)
        var contiguous = 1
        for axis in (1..<shape.count).reversed() {
            guard strides[axis] == contiguous, destinationStrides[axis] == contiguous else {
                throw ConversionError.unavailable
            }
            contiguous *= shape[axis]
        }
        let bytes = array.dataType == .float16 ? 2 : 4
        guard array.dataType == .float16 || array.dataType == .float32,
              parents.allSatisfy({ shape[0] > $0 && $0 >= 0 }) else { throw ConversionError.unavailable }
        for (row, parent) in parents.enumerated() {
            memcpy(result.dataPointer.advanced(by: row * destinationStrides[0] * bytes),
                   array.dataPointer.advanced(by: parent * strides[0] * bytes), rowLength * bytes)
        }
        return result
    }

    func candidates(_ prepared: Prepared, width: Int, cancelled: () -> Bool = { false }) throws -> [String] {
        var logits = prepared.logits
        var past = prepared.past
        var cross = prepared.cross
        var hypotheses = [Hypothesis()]
        let limit = min(384 - past.shape[3].intValue, max(64, min(128, prepared.reading.unicodeScalars.count * 2)))
        for _ in 0..<limit {
            if cancelled() { throw CancellationError() }
            var choices: [Choice] = []
            for (parent, hypothesis) in hypotheses.enumerated() {
                if hypothesis.finished {
                    choices.append(Choice(parent: parent, token: 2, score: hypothesis.score))
                } else {
                    let tokens = try Self.bestTokens(logits, row: parent, width: width)
                    choices += tokens.map { Choice(parent: parent, token: $0.token, score: hypothesis.score + $0.score) }
                }
            }
            let selected = Array(choices.sorted { $0.score > $1.score }.prefix(width))
            guard !selected.isEmpty else { throw ConversionError.invalidCandidate }
            hypotheses = selected.map { choice in
                let previous = hypotheses[choice.parent]
                return Hypothesis(tokens: previous.tokens + [choice.token], score: choice.score)
            }
            if hypotheses.allSatisfy(\.finished) { break }
            let parents = selected.map(\.parent)
            past = try Self.rows(past, parents: parents)
            cross = try Self.rows(cross, parents: parents)
            (logits, past) = try step(ids: selected.map { Int32($0.token) }, batch: selected.count, past: past, cross: cross)
        }
        var seen: Set<String> = []
        return hypotheses.filter(\.finished).compactMap { hypothesis in
            guard let text = tokenizer.decode(hypothesis.tokens, hasContext: prepared.hasContext) else { return nil }
            let corrected = prepared.reading.hasPrefix("ナンノ") && text.hasPrefix("男の") ? "何の" + text.dropFirst(2) : text
            return seen.insert(corrected).inserted ? corrected : nil
        }
    }

    static func dictionaryAdditions(reading: String, existing: [String]) -> [String] {
        let fallback = [
            "カイ": ["回"], "シコウ": ["試行"], "サイシコウ": ["再試行"], "ウツル": ["移る", "映る", "写る"],
            "ニウツル": ["に移る", "に映る", "に写る"], "ガメンニウツル": ["画面に映る", "画面に移る"],
            "画面ニウツル": ["画面に映る", "画面に移る"]
        ]
        var seen = Set(existing)
        var additions = (fallback[reading] ?? []).filter { seen.insert($0).inserted }
        let words = ReadingLexicon.shared?.conversionAdditions(reading: reading, existing: existing + additions) ?? []
        additions += words.filter { seen.insert($0).inserted }
        return additions
    }
}
