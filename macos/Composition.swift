import Foundation
import SQLite3

enum KeyboardSymbol {
    static func fullwidth(_ character: Character) -> Character? {
        guard character.unicodeScalars.count == 1, let value = character.unicodeScalars.first?.value else { return nil }
        switch value {
        case 0x2F, 0xFF65:
            return "・"
        case 0x5B, 0xFF62:
            return "「"
        case 0x5D, 0xFF63:
            return "」"
        case 0x21...0x2F, 0x3A...0x40, 0x5B...0x60, 0x7B...0x7E:
            return Unicode.Scalar(value + 0xFEE0).map(Character.init)
        case 0xFF01...0xFF0F, 0xFF1A...0xFF20, 0xFF3B...0xFF40, 0xFF5B...0xFF5E, 0x3001, 0x3002,
             0x300C...0x300F, 0x301C, 0x30FB:
            return character
        default:
            return nil
        }
    }

    static func candidates(for symbols: String) -> [String]? {
        let halfwidth = String(symbols.map { character in
            if character == "「" { return "[" }
            if character == "」" { return "]" }
            if character == "・" { return "/" }
            guard character.unicodeScalars.count == 1, let value = character.unicodeScalars.first?.value,
                  (0xFF01...0xFF5E).contains(value), let narrow = Unicode.Scalar(value - 0xFEE0) else { return character }
            return Character(narrow)
        })
        guard halfwidth != symbols else { return nil }
        let substitutions = [
            ["「": "『", "」": "』"], ["「": "［", "」": "］"], ["「": "｢", "」": "｣"],
            ["＜": "〈", "＞": "〉"], ["＜": "《", "＞": "》"], ["・": "／"], ["～": "〜"],
        ] as [[Character: Character]]
        var seen: Set<String> = [symbols, halfwidth]
        let alternatives = substitutions.map { forms in
            String(symbols.map { forms[$0] ?? $0 })
        }
        return [symbols, halfwidth] + alternatives.filter { seen.insert($0).inserted }
    }
}

struct LiteralCandidate: Equatable {
    let text: String
    let prefix: String
}

struct CorrectionGroup: Codable, Equatable {
    let reading: String
    let words: [String]
}

struct CorrectionPool {
    let groups: [CorrectionGroup]
    let candidates: [String]
    let normalSpellings: Set<String>

    init(groups: [CorrectionGroup], excluding ordinary: [String], normalSpellings: Set<String> = [], limit: Int = 30) {
        self.normalSpellings = normalSpellings
        var seen = Set(ordinary).union(normalSpellings)
        let normal = seen
        var words: [String] = []
        var selected = Array(repeating: [String](), count: groups.count)
        let depth = groups.map { $0.words.count }.max() ?? 0
        // Expose one spelling per reading before expanding the spellings of any reading.
        outer: for index in 0..<depth {
            for (position, group) in groups.enumerated() where group.words.indices.contains(index) {
                let word = group.words[index]
                if normal.contains(word) { continue }
                if !seen.contains(word) {
                    if words.count == limit { break outer }
                    seen.insert(word)
                    words.append(word)
                }
                selected[position].append(word)
            }
        }
        self.groups = zip(groups, selected).compactMap { group, words in
            words.isEmpty ? nil : CorrectionGroup(reading: group.reading, words: words)
        }
        candidates = words
    }
}

struct ConversionRequest: Equatable {
    let id = UUID()
    let prefix: String
    let reading: String
    var context = ""
    var localCandidates: [String]?
    var latin: LiteralCandidate?
    var punctuation = PunctuationPreferences()
    var alternateReading: String? = nil
    var preeditKeys: String? = nil
    var typoKeys: String? = nil

    var modelReading: String { String(reading.map(PunctuationPreferences().glyph)) }
    var alternateModelReading: String? { alternateReading.map { String($0.map(PunctuationPreferences().glyph)) } }

    // The tokenizer normalizes fullwidth digits. Match whole runs before restoring
    // their original spelling: e.g. 01 and 09 must not become 1 and 9, or 0109.
    func preservingNumbers(in words: [String]) -> [String] {
        guard localCandidates == nil, reading.contains(where: { NumberWidth.digitValue($0) != nil }) else { return words }
        let typed = NumberWidth.runs(in: reading)
        let values = typed.map { $0.compactMap(NumberWidth.digitValue) }
        return words.compactMap { word in
            let generated = NumberWidth.runs(in: word)
            var result = ""
            var start = word.startIndex
            var index = 0
            for run in generated {
                let separator = word[start..<run.startIndex]
                result += separator
                let digits = run.compactMap(NumberWidth.digitValue)
                // 3がつみっか9じ → 3月3日9時. A day read in kana is not a typed
                // digit run, even if it happens to match the following hour.
                if index > 0, separator == "月", word[run.endIndex...].hasPrefix("日"),
                   let kana = Self.calendarDays[String(digits.map(NumberWidth.halfwidth.format))],
                   reading[typed[index - 1].endIndex...].hasPrefix("がつ" + kana) {
                    result += run
                } else {
                    guard index < typed.count, digits == values[index] else { return nil }
                    result += typed[index]
                    index += 1
                }
                start = run.endIndex
            }
            guard index == typed.count else { return nil }
            return result + word[start...]
        }
    }

    private static let calendarDays = ["1": "ついたち", "2": "ふつか", "3": "みっか", "4": "よっか", "5": "いつか",
                                       "6": "むいか", "7": "なのか", "8": "ようか", "9": "ここのか", "10": "とおか",
                                       "14": "じゅうよっか", "20": "はつか", "24": "にじゅうよっか"]

    // The model can reinterpret a quantity as a surname when the final は arrives.
    // Limit the preference to a bare predicate or a new phrase after a particle.
    static func quantityPredicate(reading: String, model: String) -> String? {
        let ending = "おおすぎでは"
        let spelling = "大杉では"
        guard reading.hasSuffix(ending), model.hasSuffix(spelling) else { return nil }
        let left = reading.dropLast(ending.count)
        let before = model.dropLast(spelling.count)
        guard left.last == before.last, left.last.map({ "はがもにを、。".contains($0) }) ?? true else { return nil }
        return before + "多すぎでは"
    }

    // Retain the model's original spelling for manual selection.
    func initialCandidates(_ candidates: [String], hasPreference: Bool) -> [String] {
        guard !hasPreference, alternateReading == nil, let first = candidates.first,
              let preferred = Self.quantityPredicate(reading: reading, model: first)
                ?? ReadingLexicon.shared?.preferredCompound(reading: reading, model: first) else { return candidates }
        return [preferred] + candidates.filter { $0 != preferred }
    }

    func correctionSuggestions() -> [String] {
        guard let typoKeys, let lexicon = ReadingLexicon.shared else { return [] }
        return lexicon.suggestions(for: typoKeys, original: reading, alternate: alternateReading)
    }

    func correctionGroups() -> [CorrectionGroup] {
        guard let typoKeys, let lexicon = ReadingLexicon.shared else { return [] }
        return lexicon.correctionGroups(for: typoKeys, original: reading, alternate: alternateReading)
    }

    func correctionPool(excluding ordinary: [String]) -> CorrectionPool {
        guard typoKeys != nil else { return CorrectionPool(groups: [], excluding: ordinary) }
        let groups = correctionGroups()
        guard !groups.isEmpty else { return CorrectionPool(groups: [], excluding: ordinary) }
        let normalSpellings = ReadingLexicon.shared?.spellings(for: [reading, alternateReading].compactMap { $0 }) ?? []
        let forms = [reading, Composition.katakana(reading)] + (alternateReading.map { [$0] } ?? []) + (latin.map { [$0.text] } ?? [])
        return CorrectionPool(groups: groups, excluding: ordinary + forms, normalSpellings: Set(normalSpellings))
    }
}

enum NumberWidth: String {
    case halfwidth, fullwidth

    static func digitValue(_ character: Character) -> UInt32? {
        guard character.unicodeScalars.count == 1, let value = character.unicodeScalars.first?.value else { return nil }
        switch value {
        case 0x30...0x39: return value - 0x30
        case 0xFF10...0xFF19: return value - 0xFF10
        default: return nil
        }
    }

    func format(_ digit: UInt32) -> Character {
        Character(Unicode.Scalar((self == .halfwidth ? 0x30 : 0xFF10) + digit)!)
    }

    static func runs(in text: String) -> [Substring] {
        text.split { digitValue($0) == nil }
    }

    func candidates(for digits: [UInt32]) -> [String] {
        let other: Self = self == .halfwidth ? .fullwidth : .halfwidth
        var result = [String(digits.map(format)), String(digits.map(other.format))]
        let kanji = Array("〇一二三四五六七八九")
        let positional = String(digits.map { kanji[Int($0)] })
        let significant = Array(digits.drop(while: { $0 == 0 }))
        let largeUnits = ["", "万", "億", "兆", "京", "垓", "秭", "穣", "溝", "澗", "正", "載", "極", "恒河沙", "阿僧祇", "那由他", "不可思議", "無量大数"]
        let smallUnits = ["", "十", "百", "千"]
        if significant.isEmpty {
            result.append("零")
        } else if significant.count <= 4 * largeUnits.count {
            let leastFirst = Array(significant.reversed())
            var groups: [String] = []
            for offset in stride(from: 0, to: leastFirst.count, by: 4) {
                let group = leastFirst.dropFirst(offset).prefix(4).enumerated().reversed().compactMap { power, digit -> String? in
                    guard digit != 0 else { return nil }
                    let coefficient = digit == 1 && power > 0 ? "" : String(kanji[Int(digit)])
                    return coefficient + smallUnits[power]
                }.joined()
                if !group.isEmpty { groups.append(group + largeUnits[offset / 4]) }
            }
            result.append(groups.reversed().joined())
        }
        if !result.contains(positional) { result.append(positional) }
        return result
    }
}

enum PunctuationStyle: String, CaseIterable {
    case japanese, halfwidth, fullwidth

    var period: Character {
        switch self {
        case .japanese: return "。"
        case .halfwidth: return "."
        case .fullwidth: return "．"
        }
    }

    var comma: Character {
        switch self {
        case .japanese: return "、"
        case .halfwidth: return ","
        case .fullwidth: return "，"
        }
    }
}

struct PunctuationPreferences: Equatable {
    private static let periods = "。.．｡"
    private static let commas = "、,，､"
    var period: PunctuationStyle = .japanese
    var comma: PunctuationStyle = .japanese

    func glyph(for character: Character) -> Character {
        if Self.periods.contains(character) { return period.period }
        if Self.commas.contains(character) { return comma.comma }
        return character
    }

    static func includes(_ character: Character) -> Bool {
        periods.contains(character) || commas.contains(character)
    }
}

struct Composition {
    enum Learning {
        case none, selected, confirmedByReturn
    }

    private struct Part {
        var reading: String
        var chosen: String? = nil
        var learnedChoice: CandidateSelection? = nil
        var explicitlyChosen = false
        var temporarilyPromoted = false
        var text: String { chosen ?? reading }
    }

    private struct ConversionRanges {
        let original: ConversionRequest
        var parts: [Part]
        var active = 0

        var before: String { parts.prefix(active).map(\.text).joined() }
        var after: String { parts.dropFirst(active + 1).map(\.text).joined() }
    }

    private var textPrefix = ""
    // Backspace freezes surviving kana in textPrefix. Keep their spelling for Latin forms.
    private var editedPrefix: LiteralCandidate?
    private var roman = ""
    private var learnedSecondNReuse: Bool?
    private var manualSecondNReuse: Bool?
    private var trailingSymbols = ""
    private(set) var request: ConversionRequest?
    private(set) var displayedRequest: ConversionRequest?
    private var ordinaryCandidates: [String] = []
    private var registeredSurfaces: Set<String> = []
    private var additions: Set<String> = []
    var supplementalCandidates: Set<String> {
        additions.union(correctionCandidates).union(alternateCandidates)
    }
    private var correctionCandidates: Set<String> = []
    private var alternateCandidates: Set<String> = []
    private var characterForms: [LiteralCandidate] = []
    private(set) var showingCharacterForms = false
    private var ordinarySelection = 0
    private(set) var selection = 0
    private(set) var commitWhenReady = false
    private(set) var deferredLearning: Learning = .none
    private(set) var requestedIndex: Int?
    static let primaryCandidateCount = 9
    private var pendingMovement = 0
    private var wrappedPrimary = false

    mutating func consumePrimaryWrap() -> Bool {
        defer { wrappedPrimary = false }
        return wrappedPrimary
    }
    private var choseCandidate = false
    private var explicitlyChoseCandidate = false
    private var temporarilyPromotedCandidate: String?
    private var hasConversionResult = false
    private var ranges: ConversionRanges?

    var hasConversionRanges: Bool { ranges != nil }
    var canUseTemporaryPreference: Bool { ranges.map { $0.parts[$0.active].chosen == nil } ?? true }
    var candidates: [String] { showingCharacterForms ? characterForms.map(\.text) : ordinaryCandidates }
    var hasCharacterForms: Bool {
        displayedRequest.map { $0.localCandidates == nil || $0.latin != nil } ?? false
    }
    var candidate: String? { candidates.isEmpty ? nil : candidates[selection] }
    private func activeChoice(acceptDefault: Bool = false) -> CandidateSelection? {
        guard choseCandidate || (acceptDefault && hasConversionResult),
              !showingCharacterForms, let candidate, !correctionCandidates.contains(candidate),
              explicitlyChoseCandidate || candidate != temporarilyPromotedCandidate,
              let displayedRequest else { return nil }
        let primary = displayedRequest.reading
        var reading = primary
        if let alternate = displayedRequest.alternateReading, displayedRequest.preeditKeys != nil {
            if candidate == alternate || candidate == Self.katakana(alternate) {
                reading = alternate
            } else if candidate != primary, candidate != Self.katakana(primary) {
                reading = ReadingLexicon.shared?.reading(of: candidate, among: [Self.katakana(primary), Self.katakana(alternate)])
                    .map { $0 == Self.katakana(alternate) ? alternate : primary }
                    ?? (alternateCandidates.contains(candidate) ? alternate : primary)
            }
        }
        guard let entry = CandidateHistory.candidate(candidate, for: displayedRequest, reading: reading,
                                                   registered: reading == primary ? registeredSurfaces : []) else { return nil }
        return CandidateSelection(candidate: entry, context: displayedRequest.context, preeditKeys: displayedRequest.preeditKeys)
    }
    func choicesToLearn(_ learning: Learning) -> [CandidateSelection] {
        guard learning != .none else { return [] }
        let acceptDefault = learning == .confirmedByReturn
        guard let ranges else { return activeChoice(acceptDefault: acceptDefault).map { [$0] } ?? [] }
        var context = ranges.original.context
        return ranges.parts.enumerated().compactMap { index, part in
            let displayed = index == ranges.active ? candidate : nil
            let choice = displayed == nil ? part.learnedChoice : activeChoice(acceptDefault: acceptDefault)
            // An earlier segment may have changed since this choice was displayed.
            defer { context += displayed ?? part.text }
            guard let choice else { return nil }
            let left = String(String.UnicodeScalarView(context.unicodeScalars.suffix(64)))
            return CandidateSelection(candidate: choice.candidate, context: left, preeditKeys: choice.preeditKeys)
        }
    }

    func choiceToPreferOnce(_ learning: Learning) -> LearnedCandidate? {
        guard learning != .none else { return nil }
        if explicitlyChoseCandidate {
            guard let choice = activeChoice(), !CandidateHistory.isLatinName(choice.candidate.text) else { return nil }
            return choice.candidate
        }
        guard let ranges, let index = ranges.parts.indices.reversed().first(where: {
            $0 != ranges.active && ranges.parts[$0].explicitlyChosen
        }) else { return nil }
        guard let choice = ranges.parts[index].learnedChoice, !CandidateHistory.isLatinName(choice.candidate.text) else { return nil }
        return choice.candidate
    }
    var displayedPrefix: String {
        guard let request = displayedRequest else { return "" }
        if showingCharacterForms { return characterForms[selection].prefix }
        if let latin = request.latin, candidate == latin.text { return latin.prefix }
        return request.prefix
    }
    var markedText: String {
        if let ranges {
            return ranges.original.prefix + ranges.before + (candidate ?? ranges.parts[ranges.active].text)
                + ranges.after + trailingSymbols
        }
        if let candidate { return displayedPrefix + candidate + trailingSymbols }
        return textPrefix + readingFromRomaji(finalize: false) + trailingSymbols
    }
    var activeSelection: NSRange? {
        guard let ranges else { return nil }
        let activeText = candidate ?? ranges.parts[ranges.active].text
        return NSRange(location: ranges.original.prefix.utf16.count + ranges.before.utf16.count,
                       length: activeText.utf16.count)
    }
    var conversionClauses: [NSRange] {
        guard let ranges else { return [] }
        var location = ranges.original.prefix.utf16.count
        return ranges.parts.enumerated().map { index, part in
            let length = (index == ranges.active ? (candidate ?? part.text) : part.text).utf16.count
            defer { location += length }
            return NSRange(location: location, length: length)
        }
    }
    var activeConversionSegment: (number: Int, count: Int, reading: String)? {
        guard let ranges else { return nil }
        return (ranges.active + 1, ranges.parts.count, ranges.parts[ranges.active].reading)
    }
    var isEmpty: Bool { textPrefix.isEmpty && roman.isEmpty && trailingSymbols.isEmpty }
    var acceptsApostrophe: Bool { roman.last == "n" }

    private func readingFromRomaji(finalize: Bool) -> String {
        romanReading(finalize: finalize).text
    }

    private func romanReading(finalize: Bool) -> (text: String, literalPrefix: String) {
        if roman.contains("&") { return (roman, roman) }
        return Romaji.readingWithLiteralPrefix(roman, finalize: finalize, reuseSecondN: manualSecondNReuse ?? learnedSecondNReuse ?? false)
    }

    private mutating func updateLearnedReading(_ learnedReading: (String) -> String?) {
        learnedSecondNReuse = nil
        guard manualSecondNReuse == nil, textPrefix.isEmpty, roman.contains("nn"), roman.utf8.count <= 32,
              let learned = learnedReading(roman) else { return }
        let usual = Romaji.kana(roman, finalize: false)
        let alternate = Romaji.kana(roman, finalize: false, reuseSecondN: true)
        guard usual != alternate, !usual.contains(where: Self.isASCIILetter),
              !alternate.contains(where: Self.isASCIILetter), learned == usual || learned == alternate else { return }
        learnedSecondNReuse = learned == alternate
    }

    mutating func togglePreeditReading() -> Bool {
        guard request == nil, displayedRequest == nil, roman.contains("nn") else { return false }
        let usual = Romaji.kana(roman, finalize: false)
        let alternate = Romaji.kana(roman, finalize: false, reuseSecondN: true)
        guard usual != alternate, !usual.contains(where: Self.isASCIILetter),
              !alternate.contains(where: Self.isASCIILetter) else { return false }
        manualSecondNReuse = readingFromRomaji(finalize: false) == usual
        return true
    }

    private mutating func resetReadingPreference() {
        learnedSecondNReuse = nil
        manualSecondNReuse = nil
    }

    mutating func append(_ character: Character, learnedReading: (String) -> String? = { _ in nil }) -> Bool {
        guard textPrefix.count + roman.utf8.count + trailingSymbols.count < 512 else { return false }
        if !trailingSymbols.isEmpty {
            editedPrefix = nil
            textPrefix += readingFromRomaji(finalize: true) + trailingSymbols
            roman = ""
            resetReadingPreference()
            trailingSymbols = ""
        }
        roman.append(character)
        updateLearnedReading(learnedReading)
        resetPending()
        return true
    }

    mutating func appendPunctuation(_ character: Character, preferences: PunctuationPreferences = .init()) -> Bool {
        guard PunctuationPreferences.includes(character) else { return false }
        return appendLiteral(String(preferences.glyph(for: character)))
    }

    mutating func appendLiteral(_ text: String) -> Bool {
        guard textPrefix.count + roman.utf8.count + trailingSymbols.count < 512 else { return false }
        editedPrefix = nil
        textPrefix += readingFromRomaji(finalize: true) + trailingSymbols + text
        roman = ""
        resetReadingPreference()
        trailingSymbols = ""
        resetPending()
        return true
    }

    mutating func appendTrailingSymbol(_ punctuation: Character) -> Bool {
        guard textPrefix.count + roman.utf8.count + trailingSymbols.count < 512 else { return false }
        // Keep a Latin pair editable as one token. Freezing the left side as
        // kana here would lose its spelling when the next letter arrives.
        if punctuation == "＆", trailingSymbols.isEmpty, editedPrefix == nil,
           roman.allSatisfy(Self.isASCIILetter),
           readingFromRomaji(finalize: true).contains(where: Self.isASCIILetter) {
            roman.append("&")
            resetReadingPreference()
            resetPending()
            return true
        }
        trailingSymbols.append(punctuation)
        return true
    }

    mutating func backspace() {
        if !trailingSymbols.isEmpty {
            trailingSymbols.removeLast()
            if ranges == nil { resetPending() }
            return
        }
        if displayedRequest != nil || ranges != nil {
            _ = cancelConversion()
        }
        resetPending()
        guard !isEmpty else { return }
        if roman.contains("&") {
            roman.removeLast()
            resetReadingPreference()
            return
        }
        let source = latinCandidate
        var text = markedText
        text.removeLast()
        let suffix = text.reversed().prefix { character in
            character.asciiValue.map { (97...122).contains($0) || $0 == 39 || $0 == 45 } ?? false
        }
        roman = String(suffix.reversed())
        textPrefix = String(text.dropLast(suffix.count))
        editedPrefix = source.flatMap { spellingAfterDeletion($0) }
        resetReadingPreference()
    }

    private func spellingAfterDeletion(_ source: LiteralCandidate) -> LiteralCandidate? {
        guard textPrefix.hasPrefix(source.prefix), textPrefix.count > source.prefix.count else { return nil }
        let remaining = textPrefix.dropFirst(source.prefix.count)
        let reuse = manualSecondNReuse ?? learnedSecondNReuse ?? false
        var keys = source.text
        // Match the surviving reading to an actual key boundary, including final ん.
        // The parser consumes at most four keys per syllable.
        for _ in 0..<4 {
            guard !keys.isEmpty else { break }
            let removed = keys.removeLast()
            let reading = Romaji.readingWithLiteralPrefix(keys, finalize: true, reuseSecondN: reuse).text
            // The first consonant of a doubled pair only produces っ with lookahead.
            let doubled = remaining.last == "っ" && keys.last == removed
                && reading.last == removed && reading.dropLast() == remaining.dropLast()
            if reading == remaining || doubled {
                return LiteralCandidate(text: keys, prefix: source.prefix)
            }
        }
        return nil
    }

    @discardableResult
    mutating func cancelConversion() -> Bool {
        guard let active = ranges?.original ?? displayedRequest ?? request else { return false }
        let ending = trailingSymbols
        var restored = Composition()
        if active.alternateReading != nil || active.typoKeys != nil || roman.contains("&") {
            restored.editedPrefix = editedPrefix
            restored.textPrefix = textPrefix
            restored.roman = roman
            restored.learnedSecondNReuse = learnedSecondNReuse
            restored.manualSecondNReuse = manualSecondNReuse
        } else {
            restored.textPrefix = active.prefix + active.reading
            restored.editedPrefix = active.latin
        }
        restored.trailingSymbols = ending
        self = restored
        return true
    }

    private var latinCandidate: LiteralCandidate? {
        if let editedPrefix {
            return LiteralCandidate(text: editedPrefix.text + roman, prefix: editedPrefix.prefix)
        }
        let asciiPrefix = textPrefix.reversed().prefix(while: Self.isASCIILetter)
        let typedLatin = String(asciiPrefix.reversed()) + roman
        guard typedLatin.contains(where: Self.isASCIILetter) else { return nil }
        return LiteralCandidate(text: typedLatin, prefix: String(textPrefix.dropLast(asciiPrefix.count)))
    }

    mutating func beginConversion(numberWidth: NumberWidth = .halfwidth, punctuation: PunctuationPreferences = .init(),
                                  context: () -> String? = { "" }) -> ConversionRequest? {
        guard !isEmpty, request == nil, candidate == nil else { return nil }
        let romanReading = romanReading(finalize: true)
        let kana = romanReading.text
        let text = textPrefix + kana
        if text.isEmpty, let forms = KeyboardSymbol.candidates(for: trailingSymbols) {
            let next = ConversionRequest(prefix: "", reading: trailingSymbols, localCandidates: forms)
            textPrefix = trailingSymbols
            trailingSymbols = ""
            request = next
            return next
        }
        func isKana(_ character: Character) -> Bool {
            character.unicodeScalars.allSatisfy {
                (0x3041...0x3096).contains($0.value) || $0.value == 0x30FC
            }
        }
        // Digits freeze the preceding romaji, but do not end a Japanese conversion.
        // Do not absorb a decimal, identifier or previous sentence across a separator.
        let reversed = text.reversed()
        let ending = reversed.prefix(while: PunctuationPreferences.includes)
        let mixed = reversed.dropFirst(ending.count).prefix { isKana($0) || NumberWidth.digitValue($0) != nil }
        let convertTogether = mixed.count + ending.count <= 128 && mixed.contains(where: isKana)
            && mixed.contains { NumberWidth.digitValue($0) != nil }
        let digits = reversed.prefix { NumberWidth.digitValue($0) != nil }
        if !digits.isEmpty && !convertTogether {
            let values = digits.reversed().compactMap(NumberWidth.digitValue)
            let next = ConversionRequest(prefix: String(text.dropLast(digits.count)),
                                         reading: String(digits.reversed()), localCandidates: numberWidth.candidates(for: values))
            request = next
            return next
        }
        let latin = latinCandidate
        let japaneseSuffix = kana.dropFirst(romanReading.literalPrefix.count)
        let mixedLatin = !romanReading.literalPrefix.isEmpty && !japaneseSuffix.isEmpty
            && !japaneseSuffix.contains(where: Self.isASCIILetter)
        let typoKeys = textPrefix.isEmpty && !mixedLatin && Romaji.canCorrect(roman, reading: kana) ? roman : nil
        if let latin, (kana.contains(where: Self.isASCIILetter) && !mixedLatin) || (roman.isEmpty && textPrefix.last.map(Self.isASCIILetter) == true) {
            let left = String(String.UnicodeScalarView(((context() ?? "") + latin.prefix).unicodeScalars.suffix(64)))
            var local = ConversionRequest(prefix: latin.prefix, reading: String(text.dropFirst(latin.prefix.count)),
                                          context: left, latin: latin, typoKeys: typoKeys)
            local.localCandidates = [latin.text] + local.correctionSuggestions()
            request = local
            return local
        }
        let suffix = convertTogether ? reversed.prefix(ending.count + mixed.count) : reversed.prefix {
            PunctuationPreferences.includes($0) || isKana($0)
        }
        guard (1...128).contains(suffix.count) else { return nil }
        let prefix = String(text.dropLast(suffix.count))
        let context = context()
        let left = String(String.UnicodeScalarView(((context ?? "") + prefix).unicodeScalars.suffix(64)))
        let reading = String(suffix.reversed())
        var alternateReading: String?
        if roman.contains("nn") {
            let usual = Romaji.readingWithLiteralPrefix(roman, finalize: true).text
            let alternate = kana == usual ? Romaji.readingWithLiteralPrefix(roman, finalize: true, reuseSecondN: true).text : usual
            if alternate != kana {
                let other = (textPrefix + alternate).dropFirst(prefix.count)
                if (1...128).contains(other.count) { alternateReading = String(other) }
            }
        }
        let preeditKeys: String? = if let alternateReading, context != nil, textPrefix.isEmpty, roman.utf8.count <= 32,
                                      CandidateHistory.canLearn(reading), CandidateHistory.canLearn(alternateReading) {
            roman
        } else {
            nil
        }
        let next = ConversionRequest(prefix: prefix, reading: reading, context: left,
                                     localCandidates: Self.literalPunctuationCandidates(for: reading), latin: latin,
                                     punctuation: punctuation, alternateReading: alternateReading, preeditKeys: preeditKeys,
                                     typoKeys: typoKeys)
        request = next
        return next
    }

    mutating func resizeConversionRange(by offset: Int) -> ConversionRequest? {
        guard let original = ranges?.original ?? displayedRequest ?? request, original.localCandidates == nil else { return nil }
        var layout = ranges ?? ConversionRanges(original: original, parts: [Part(reading: original.reading)])
        let active = layout.active
        let adjacent = active + 1
        var reading = layout.parts[active].reading
        if offset < 0 {
            guard reading.count > 1 else { return nil }
            let moved = String(reading.removeLast())
            if layout.parts.indices.contains(adjacent) {
                layout.parts[adjacent] = Part(reading: moved + layout.parts[adjacent].reading)
            } else {
                layout.parts.append(Part(reading: moved))
            }
        } else {
            guard layout.parts.indices.contains(adjacent) else { return nil }
            var remainder = layout.parts[adjacent].reading
            reading.append(remainder.removeFirst())
            if remainder.isEmpty {
                layout.parts.remove(at: adjacent)
            } else {
                layout.parts[adjacent] = Part(reading: remainder)
            }
        }
        layout.parts[active] = Part(reading: reading)
        return beginRangeConversion(layout)
    }

    mutating func moveConversionFocus(by offset: Int) -> ConversionRequest? {
        guard var layout = ranges, layout.parts.indices.contains(layout.active + offset) else { return nil }
        if let candidate {
            layout.parts[layout.active].chosen = candidate
            layout.parts[layout.active].learnedChoice = activeChoice(acceptDefault: offset > 0)
            layout.parts[layout.active].explicitlyChosen = explicitlyChoseCandidate
            layout.parts[layout.active].temporarilyPromoted = !explicitlyChoseCandidate && candidate == temporarilyPromotedCandidate
        }
        layout.active += offset
        return beginRangeConversion(layout)
    }

    private mutating func beginRangeConversion(_ layout: ConversionRanges) -> ConversionRequest {
        ranges = layout
        resetPending()
        displayedRequest = nil
        wrappedPrimary = false
        ordinaryCandidates = []
        correctionCandidates = []
        characterForms = []
        showingCharacterForms = false
        ordinarySelection = 0
        selection = 0
        choseCandidate = false
        explicitlyChoseCandidate = false
        temporarilyPromotedCandidate = nil
        hasConversionResult = false

        let context = String(String.UnicodeScalarView((layout.original.context + layout.before).unicodeScalars.suffix(64)))
        let reading = layout.parts[layout.active].reading
        let next = ConversionRequest(prefix: layout.original.prefix + layout.before, reading: reading, context: context,
                                     localCandidates: Self.literalPunctuationCandidates(for: reading),
                                     punctuation: layout.original.punctuation)
        request = next
        return next
    }

    private static func isASCIILetter(_ character: Character) -> Bool {
        character.asciiValue.map { (65...90).contains($0) || (97...122).contains($0) } ?? false
    }

    private static func literalPunctuationCandidates(for reading: String) -> [String]? {
        guard reading.allSatisfy(PunctuationPreferences.includes) else { return nil }
        let alternatives = PunctuationStyle.allCases.map { style in
            String(reading.map(PunctuationPreferences(period: style, comma: style).glyph))
        }
        let periods = String(reading.map(PunctuationPreferences().glyph))
        let ellipsis = periods == "。。" ? ["‥"] : periods == "。。。" ? ["…"] : []
        return [reading] + alternatives.filter { $0 != reading } + ellipsis
    }

    private static func applyingPunctuation(_ preferences: PunctuationPreferences, to candidate: String, reading: String) -> String {
        let ending = reading.reversed().prefix(while: PunctuationPreferences.includes)
        let generatedEnding = ending.isEmpty ? 0 : candidate.reversed().prefix(while: PunctuationPreferences.includes).count
        let body = candidate.dropLast(generatedEnding).map { character in
            "。、".contains(character) ? preferences.glyph(for: character) : character
        }
        return String(body) + String(ending.reversed().map(preferences.glyph))
    }

    mutating func finishConversion(_ completed: ConversionRequest, candidates results: [String],
                                   alternateCandidate: String? = nil, initialCorrections: [String] = [],
                                   temporaryCandidate: String? = nil, supplements: Set<String> = [],
                                   registered: Set<String> = []) -> Bool {
        guard request == completed else { return false }
        request = nil
        guard !results.isEmpty || ranges != nil else {
            pendingMovement = 0
            return true
        }
        displayedRequest = completed
        hasConversionResult = !results.isEmpty
        registeredSurfaces = registered
        additions = supplements
        alternateCandidates = Set(alternateCandidate.map { [$0] } ?? [])
        var seen: Set<String> = []
        let defaults = completed.localCandidates == nil ? [completed.reading, Self.katakana(completed.reading)] : []
        let latin = completed.latin.map { [$0.text] } ?? []
        let activePart = ranges.map { $0.parts[$0.active] }
        let chosen = activePart?.chosen
        temporarilyPromotedCandidate = activePart?.temporarilyPromoted == true ? chosen : temporaryCandidate
        var converted = completed.preservingNumbers(in: results)
        if completed.localCandidates == nil, completed.reading.contains(where: PunctuationPreferences.includes),
           let first = converted.first {
            converted = converted.map { Self.applyingPunctuation(completed.punctuation, to: $0, reading: completed.reading) }
            let forms = PunctuationStyle.allCases.map { style in
                Self.applyingPunctuation(.init(period: style, comma: style), to: first, reading: completed.reading)
            }
            converted.insert(contentsOf: forms, at: 1)
        }
        let alternateKana = completed.preeditKeys == nil ? [] : (completed.alternateReading.map { [$0] } ?? [])
        ordinaryCandidates = (converted + defaults + latin + (chosen.map { [$0] } ?? []) + alternateKana)
            .filter { seen.insert($0).inserted }
        if !initialCorrections.isEmpty {
            _ = addCorrections(initialCorrections, for: completed, limit: 30)
        }
        if let chosen, let index = candidates.firstIndex(of: chosen) {
            selection = index
            choseCandidate = activePart?.learnedChoice != nil
            explicitlyChoseCandidate = activePart?.explicitlyChosen == true
        }
        _ = moveCandidate(by: pendingMovement)
        pendingMovement = 0
        return true
    }

    static func katakana(_ reading: String) -> String {
        String(String.UnicodeScalarView(reading.unicodeScalars.map { scalar in
            (0x3041...0x3096).contains(scalar.value) ? Unicode.Scalar(scalar.value + 0x60) ?? scalar : scalar
        }))
    }

    private static func characterForms(for request: ConversionRequest) -> [LiteralCandidate] {
        var forms: [LiteralCandidate] = []
        if request.localCandidates == nil {
            let katakana = katakana(request.reading)
            let kana = [request.reading, katakana, katakana.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? katakana]
            forms += kana.map { LiteralCandidate(text: $0, prefix: request.prefix) }
        }
        if let latin = request.latin {
            let lower = latin.text.lowercased()
            let upper = latin.text.uppercased()
            let capitalized = lower.prefix(1).uppercased() + lower.dropFirst()
            let halfwidth = [latin.text, lower, upper, capitalized]
            let fullwidth = halfwidth.compactMap { $0.applyingTransform(.fullwidthToHalfwidth, reverse: true) }
            forms += (halfwidth + fullwidth).map { LiteralCandidate(text: $0, prefix: latin.prefix) }
        }
        var seen: Set<String> = []
        return forms.filter { seen.insert($0.prefix + $0.text).inserted }
    }

    mutating func setCharacterForms(_ show: Bool) -> Bool {
        guard let request = displayedRequest, hasCharacterForms, showingCharacterForms != show else { return false }
        if show {
            if characterForms.isEmpty { characterForms = Self.characterForms(for: request) }
            ordinarySelection = selection
        }
        showingCharacterForms = show
        selection = show ? 0 : ordinarySelection
        return true
    }

    mutating func addAlternatives(_ results: [String], for completed: ConversionRequest, alternate: [String] = [],
                                  dictionary: Set<String> = []) -> Bool {
        guard displayedRequest == completed else { return false }
        var seen = Set(ordinaryCandidates)
        let converted = completed.reading.contains(where: PunctuationPreferences.includes)
            ? results.map { Self.applyingPunctuation(completed.punctuation, to: $0, reading: completed.reading) } : results
        let newCandidates = completed.preservingNumbers(in: converted).filter { seen.insert($0).inserted }
        if !dictionary.isEmpty {
            let entries = zip(results, converted).compactMap { dictionary.contains($0) ? $1 : nil }
            additions.formUnion(completed.preservingNumbers(in: entries))
        }
        ordinaryCandidates.append(contentsOf: newCandidates)
        let alternateNew = completed.preservingNumbers(in: alternate).filter { seen.insert($0).inserted }
        alternateCandidates.formUnion(alternateNew)
        ordinaryCandidates.append(contentsOf: alternateNew)
        return !newCandidates.isEmpty || !alternateNew.isEmpty
    }

    mutating func addCorrections(_ results: [String], for completed: ConversionRequest, limit: Int? = nil) -> Bool {
        guard displayedRequest == completed else { return false }
        var seen = Set(ordinaryCandidates)
        let unique = completed.preservingNumbers(in: results).filter { seen.insert($0).inserted }
        let newCandidates = limit.map { Array(unique.prefix(max(0, $0 - correctionCandidates.count))) } ?? unique
        correctionCandidates.formUnion(newCandidates)
        ordinaryCandidates.append(contentsOf: newCandidates)
        return !newCandidates.isEmpty
    }

    private mutating func resetPending() {
        request = nil
        commitWhenReady = false
        deferredLearning = .none
        requestedIndex = nil
        pendingMovement = 0
    }

    mutating func deferMovement(by offset: Int) -> Bool {
        guard request != nil else { return false }
        pendingMovement += offset
        return true
    }

    mutating func deferCommit(at index: Int? = nil, learning: Learning = .none) -> Bool {
        guard request != nil else { return false }
        commitWhenReady = true
        deferredLearning = learning
        requestedIndex = index
        return true
    }

    mutating func resolveNumber() -> Bool {
        guard let index = requestedIndex else { return false }
        resetPending()
        return selectCandidate(at: index)
    }

    mutating func selectCandidate(_ text: String) -> Bool {
        guard let index = candidates.firstIndex(of: text) else { return false }
        return selectCandidate(at: index)
    }

    mutating func selectCandidate(at index: Int) -> Bool {
        guard candidates.indices.contains(index) else { return false }
        selection = index
        if !showingCharacterForms {
            choseCandidate = true
            explicitlyChoseCandidate = true
        }
        return true
    }

    mutating func moveCandidate(by offset: Int) -> String? {
        guard !candidates.isEmpty else { return nil }
        // Ranked order and the sorted side columns use different indices.
        // Moving past the ranked list opens the panel without selecting a side hit.
        let primary = !showingCharacterForms && candidates.count > Self.primaryCandidateCount
            && selection < Self.primaryCandidateCount
        let size = primary ? Self.primaryCandidateCount : candidates.count
        let destination = selection + offset
        wrappedPrimary = primary && !(0..<size).contains(destination)
        let next = (destination % size + size) % size
        if !showingCharacterForms, next != selection || wrappedPrimary {
            choseCandidate = true
            explicitlyChoseCandidate = true
        }
        selection = next
        return candidate
    }

    mutating func commit() -> String {
        let text = candidate == nil && ranges == nil ? textPrefix + readingFromRomaji(finalize: true) + trailingSymbols : markedText
        self = Composition()
        return text
    }

    mutating func cancel() {
        self = Composition()
    }
}

private extension Character {
    var isIdeograph: Bool {
        unicodeScalars.allSatisfy { $0.properties.isIdeographic }
    }
}

final class ReadingLexicon {
    static let shared = Bundle.main.url(forResource: "words", withExtension: "sqlite3", subdirectory: "ja-lexicon")
        .flatMap(ReadingLexicon.init)

    private let connection: OpaquePointer

    private init?(_ url: URL) {
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let database else {
            sqlite3_close(database)
            return nil
        }
        connection = database
    }

    deinit { sqlite3_close(connection) }

    func suggestions(for keys: String, original: String, alternate: String?) -> [String] {
        var statement: OpaquePointer?
        let sql = "SELECT candidates FROM words WHERE reading = ?"
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        let originals = [original, alternate].compactMap { $0 }
        guard originals.allSatisfy({ lookup($0, using: statement).isEmpty }) else { return [] }
        let readings = Romaji.correctedReadings(keys, excluding: originals)
        // The dictionary preserves the spelling order per reading but has no comparable frequency score.
        // Prefer readings with more dictionary spellings, breaking ties by edit order.
        func rankedWords(_ readings: [String]) -> [String] {
            let matches = readings.enumerated().compactMap { index, reading -> (index: Int, words: [String])? in
                let words = lookup(reading, using: statement)
                return words.isEmpty ? nil : (index, words)
            }.sorted { lhs, rhs in
                lhs.words.count == rhs.words.count ? lhs.index < rhs.index : lhs.words.count > rhs.words.count
            }
            guard let best = matches.first else { return [] }
            return Array(best.words.prefix(3)) + matches.dropFirst().compactMap { $0.words.first }
        }
        let transposed = rankedWords(readings.transposed)
        let inserted = rankedWords(readings.inserted)
        let removed = rankedWords(readings.removed)
        // Retain the first transposition candidates and expose missing and extra keystrokes alongside them.
        let ordered = Array(transposed.prefix(1)) + Array(inserted.prefix(1)) + Array(transposed.dropFirst().prefix(2))
            + Array(removed.prefix(1)) + Array(inserted.dropFirst()) + Array(transposed.dropFirst(3)) + Array(removed.dropFirst())
        var seen: Set<String> = []
        return Array(ordered.filter { seen.insert($0).inserted }.prefix(5))
    }

    private func lookup(_ reading: String, using statement: OpaquePointer?) -> [String] {
        defer { sqlite3_reset(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(statement, 1, Composition.katakana(reading), -1, transient) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return [] }
        return String(cString: text).split(separator: "\n").map(String.init)
    }

    func spellings(for readings: [String]) -> [String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "SELECT candidates FROM words WHERE reading = ?", -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        return readings.flatMap { lookup($0, using: statement) }
    }

    // Align a single replacement against the original reading. A particle
    // in the surface alone is insufficient: it may also occur inside a word.
    func preferredCompound(reading: String, model: String) -> String? {
        guard (5...64).contains(reading.count), model.count <= 64,
              model.unicodeScalars.contains(where: { $0.properties.isIdeographic }) else { return nil }
        let input = Array(reading)
        let output = Array(model)
        let particles = "をはがのにでともへ"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "SELECT candidates FROM words WHERE reading = ?", -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        var cache: [String: [String]] = [:]
        func words(_ key: String) -> [String] {
            if let found = cache[key] { return found }
            let found = lookup(key, using: statement)
            cache[key] = found
            return found
        }

        func replacement(at start: Int, offset: Int) -> String? {
            let head = output[start...].prefix { !particles.contains($0) }
            guard head.count <= 14, head.contains(where: { $0.isIdeograph }),
                  head.allSatisfy({ $0.isIdeograph || ("ぁ"..."ゖ").contains($0) }) else { return nil }
            let rest = output[(start + head.count)...]
            let boundary = rest.prefix { ("ぁ"..."ゖ").contains($0) }
            let limit = min(offset + 14, input.count)
            var result: String?
            for stop in (offset + 5)...limit {
                guard rest.isEmpty ? stop == input.count : input[stop...].starts(with: boundary) else { continue }
                let key = String(input[offset..<stop])
                let matches = words(key)
                guard matches.count == 1, let word = matches.first,
                      Self.supportsCompound(word, reading: key, original: head) else { continue }
                // Two plausible alignments, or an already correct spelling.
                guard result == nil, !word.elementsEqual(head) else { return nil }
                result = String(output[..<start]) + word + rest
            }
            return result
        }

        // Advance past literal kana or a dictionary-confirmed prefix. Stop
        // rather than guessing the alignment of an unknown name or verb.
        var start = 0
        var offset = 0
        while start < output.count && offset + 5 <= input.count {
            if let result = replacement(at: start, offset: offset) {
                return result
            }
            if output[start] == input[offset] {
                start += 1
                offset += 1
            } else {
                let run = output[start...].prefix { $0.isIdeograph }
                guard !run.isEmpty, start + run.count < output.count else { break }
                let anchor = output[start + run.count]
                let ends = (offset...min(offset + 14, input.count - 1)).filter {
                    input[$0] == anchor && $0 > offset && words(String(input[offset..<$0])).contains(String(run))
                }
                guard ends.count == 1, let next = ends.first else { break }
                start += run.count
                offset = next
            }
        }
        return nil
    }

    private static func supportsCompound(_ word: String, reading: String, original: ArraySlice<Character>) -> Bool {
        let loan = word.prefix { ("ァ"..."ヺ").contains($0) || $0 == "ー" }
        let ending = word.dropFirst(loan.count)
        guard !ending.isEmpty, ending.allSatisfy({ $0.isIdeograph }) else { return false }
        if !loan.isEmpty {
            return loan.count >= 3 && Composition.katakana(reading).hasPrefix(loan)
        }
        // Preserve meaningful endings such as 済 even when the dictionary
        // contains only the full compound ending in 性.
        return word.count >= 3 && word.suffix(2).elementsEqual(original.suffix(2))
    }

    func conversionAdditions(reading: String, existing: [String]) -> [String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "SELECT candidates FROM words WHERE reading = ?", -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var cache: [String: [String]] = [:]
        func words(_ kana: String) -> [String] {
            if let cached = cache[kana] { return cached }
            let result = lookup(kana, using: statement)
            cache[kana] = result
            return result
        }
        var seen = Set(existing)
        var result = words(reading).filter { seen.insert($0).inserted }
        let limit = max(result.count, 4)
        for surface in existing where result.count < limit {
            let input = Array(reading)
            let written = Array(surface)
            let shared = zip(input.reversed(), Composition.katakana(surface).reversed()).prefix { $0 == $1 }.count
            guard shared > 0 else { continue }
            let suffix = String(input.suffix(shared))
            let surfaceEnd = written.count - shared
            let pastPatterns = ["イテ", "イデ", "イタ", "イダ", "ッテ", "ッタ", "ンデ", "ンダ", "シテ", "シタ"]
            var alternatives: [String] = []
            if pastPatterns.contains(where: suffix.hasPrefix) {
                let readingEnd = input.count - shared + 1
                let stem = String(written.prefix(surfaceEnd + 1))
                let ending = String(written.dropFirst(surfaceEnd + 1))
                if readingEnd >= 2, let last = stem.last {
                    for length in stride(from: min(6, readingEnd), through: 2, by: -1) {
                        let spellings = words(String(input[(readingEnd - length)..<readingEnd])).filter { $0.count > 1 && $0.last == last }
                        if let matched = spellings.first(where: stem.hasSuffix) {
                            alternatives = spellings.map { String(stem.dropLast(matched.count)) + $0 + ending }
                            break
                        }
                    }
                }
            }
            if alternatives.isEmpty, let negative = suffix.dropFirst().range(of: "ナイ") {
                let offset = suffix.distance(from: suffix.startIndex, to: negative.lowerBound)
                let ending = surfaceEnd + offset
                for length in stride(from: min(4, offset), through: 1, by: -1) {
                    let kana = String(Array(suffix)[(offset - length)..<offset])
                    let spellings = words(kana)
                    if spellings.count == 1, words(kana + "ル").contains(spellings[0] + "る") {
                        alternatives = [String(written.prefix(ending - length)) + spellings[0] + String(written.dropFirst(ending))]
                        break
                    }
                }
            }
            for word in alternatives where result.count < limit && seen.insert(word).inserted { result.append(word) }
        }
        return result
    }

    func correctionGroups(for keys: String, original: String, alternate: String?) -> [CorrectionGroup] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "SELECT candidates FROM words WHERE reading = ?", -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        let readings = Romaji.correctedReadings(keys, excluding: [original, alternate].compactMap { $0 })
        let edits = [readings.transposed, readings.inserted, readings.removed].map { group in
            group.compactMap { reading -> CorrectionGroup? in
                let words = lookup(reading, using: statement)
                return words.isEmpty ? nil : CorrectionGroup(reading: reading, words: words)
            }
        }
        var result: [CorrectionGroup] = []
        for index in 0..<(edits.map { $0.count }.max() ?? 0) {
            for group in edits where group.indices.contains(index) {
                result.append(group[index])
            }
        }
        return result
    }

    func reading(of candidate: String, among readings: [String]) -> String? {
        let sql = "SELECT reading, candidates FROM words WHERE reading IN (?, ?)"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, reading) in readings.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index + 1), reading, -1, transient) == SQLITE_OK else { return nil }
        }
        var match: String?
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 1),
               String(cString: text).split(separator: "\n").contains(where: { $0 == candidate }),
               let reading = sqlite3_column_text(statement, 0) {
                guard match == nil else { return nil }
                match = String(cString: reading)
            }
            status = sqlite3_step(statement)
        }
        return status == SQLITE_DONE ? match : nil
    }
}

enum Romaji {
    private static let syllables = [
        "a": "あ", "i": "い", "u": "う", "e": "え", "o": "お",
        "ka": "か", "ki": "き", "ku": "く", "ke": "け", "ko": "こ",
        "sa": "さ", "shi": "し", "si": "し", "su": "す", "se": "せ", "so": "そ",
        "ta": "た", "chi": "ち", "ti": "ち", "tsu": "つ", "tu": "つ", "te": "て", "to": "と",
        "na": "な", "ni": "に", "nu": "ぬ", "ne": "ね", "no": "の",
        "ha": "は", "hi": "ひ", "fu": "ふ", "hu": "ふ", "he": "へ", "ho": "ほ",
        "ma": "ま", "mi": "み", "mu": "む", "me": "め", "mo": "も",
        "ya": "や", "yu": "ゆ", "ye": "いぇ", "yo": "よ",
        "ra": "ら", "ri": "り", "ru": "る", "re": "れ", "ro": "ろ",
        "wa": "わ", "wi": "うぃ", "wu": "う", "we": "うぇ", "wo": "を",
        "wha": "うぁ", "whi": "うぃ", "whu": "う", "whe": "うぇ", "who": "うぉ",
        "ga": "が", "gi": "ぎ", "gu": "ぐ", "ge": "げ", "go": "ご",
        "za": "ざ", "ji": "じ", "zi": "じ", "zu": "ず", "ze": "ぜ", "zo": "ぞ",
        "da": "だ", "di": "ぢ", "du": "づ", "de": "で", "do": "ど",
        "ba": "ば", "bi": "び", "bu": "ぶ", "be": "べ", "bo": "ぼ",
        "pa": "ぱ", "pi": "ぴ", "pu": "ぷ", "pe": "ぺ", "po": "ぽ",
        "kya": "きゃ", "kyi": "きぃ", "kyu": "きゅ", "kye": "きぇ", "kyo": "きょ",
        "gya": "ぎゃ", "gyi": "ぎぃ", "gyu": "ぎゅ", "gye": "ぎぇ", "gyo": "ぎょ",
        "sha": "しゃ", "shu": "しゅ", "she": "しぇ", "sho": "しょ",
        "sya": "しゃ", "syi": "しぃ", "syu": "しゅ", "sye": "しぇ", "syo": "しょ",
        "ja": "じゃ", "ju": "じゅ", "je": "じぇ", "jo": "じょ",
        "jya": "じゃ", "jyi": "じぃ", "jyu": "じゅ", "jye": "じぇ", "jyo": "じょ",
        "zya": "じゃ", "zyi": "じぃ", "zyu": "じゅ", "zye": "じぇ", "zyo": "じょ",
        "cha": "ちゃ", "chu": "ちゅ", "che": "ちぇ", "cho": "ちょ",
        "tya": "ちゃ", "tyi": "ちぃ", "tyu": "ちゅ", "tye": "ちぇ", "tyo": "ちょ",
        "cya": "ちゃ", "cyi": "ちぃ", "cyu": "ちゅ", "cye": "ちぇ", "cyo": "ちょ",
        "dya": "ぢゃ", "dyi": "ぢぃ", "dyu": "ぢゅ", "dye": "ぢぇ", "dyo": "ぢょ",
        "nya": "にゃ", "nyi": "にぃ", "nyu": "にゅ", "nye": "にぇ", "nyo": "にょ",
        "hya": "ひゃ", "hyi": "ひぃ", "hyu": "ひゅ", "hye": "ひぇ", "hyo": "ひょ",
        "bya": "びゃ", "byi": "びぃ", "byu": "びゅ", "bye": "びぇ", "byo": "びょ",
        "pya": "ぴゃ", "pyi": "ぴぃ", "pyu": "ぴゅ", "pye": "ぴぇ", "pyo": "ぴょ",
        "mya": "みゃ", "myi": "みぃ", "myu": "みゅ", "mye": "みぇ", "myo": "みょ",
        "rya": "りゃ", "ryi": "りぃ", "ryu": "りゅ", "rye": "りぇ", "ryo": "りょ",
        "tsa": "つぁ", "tsi": "つぃ", "tse": "つぇ", "tso": "つぉ",
        "tha": "てゃ", "thi": "てぃ", "thu": "てゅ", "the": "てぇ", "tho": "てょ",
        "dha": "でゃ", "dhi": "でぃ", "dhu": "でゅ", "dhe": "でぇ", "dho": "でょ",
        "twa": "とぁ", "twi": "とぃ", "twu": "とぅ", "twe": "とぇ", "two": "とぉ",
        "dwa": "どぁ", "dwi": "どぃ", "dwu": "どぅ", "dwe": "どぇ", "dwo": "どぉ",
        "fa": "ふぁ", "fi": "ふぃ", "fe": "ふぇ", "fo": "ふぉ",
        "fya": "ふゃ", "fyu": "ふゅ", "fyo": "ふょ",
        "va": "ゔぁ", "vi": "ゔぃ", "vu": "ゔ", "ve": "ゔぇ", "vo": "ゔぉ",
        "vya": "ゔゃ", "vyi": "ゔぃ", "vyu": "ゔゅ", "vye": "ゔぇ", "vyo": "ゔょ",
        "xa": "ぁ", "xi": "ぃ", "xu": "ぅ", "xe": "ぇ", "xo": "ぉ",
        "la": "ぁ", "li": "ぃ", "lu": "ぅ", "le": "ぇ", "lo": "ぉ",
        "xya": "ゃ", "xyi": "ぃ", "xyu": "ゅ", "xye": "ぇ", "xyo": "ょ", "xwa": "ゎ",
        "lya": "ゃ", "lyi": "ぃ", "lyu": "ゅ", "lye": "ぇ", "lyo": "ょ", "lwa": "ゎ",
        "xtu": "っ", "xtsu": "っ", "ltu": "っ", "ltsu": "っ", "-": "ー",
    ]
    private static let vowels = "aiueo"

    static func canCorrect(_ roman: String, reading: String) -> Bool {
        (3...32).contains(roman.utf8.count) && roman.utf8.allSatisfy { (97...122).contains($0) }
            && reading.unicodeScalars.contains { (0x3041...0x3096).contains($0.value) }
    }

    struct CorrectedReadings {
        var transposed: [String] = []
        var inserted: [String] = []
        var removed: [String] = []
    }

    static func correctedReadings(_ roman: String, excluding original: [String]) -> CorrectedReadings {
        var keys = Array(roman.utf8)
        var seen = Set(original)
        var readings = CorrectedReadings()
        func correctedReadings() -> [String] {
            let spelling = String(decoding: keys, as: UTF8.self)
            var variants = [kana(spelling, finalize: true)]
            if spelling.contains("nn") {
                variants.append(kana(spelling, finalize: true, reuseSecondN: true))
            }
            return variants.filter { reading in
                !reading.utf8.contains(where: { (97...122).contains($0) }) && seen.insert(reading).inserted
            }
        }
        // One pair of neighboring keystrokes may have arrived in the opposite order.
        for index in keys.indices.dropLast() where keys[index] != keys[index + 1] {
            keys.swapAt(index, index + 1)
            readings.transposed.append(contentsOf: correctedReadings())
            keys.swapAt(index, index + 1)
        }
        // Try one missing letter, including either end of the input.
        for index in 0...keys.count {
            keys.insert(97, at: index)
            for letter in UInt8(97)...UInt8(122) {
                keys[index] = letter
                readings.inserted.append(contentsOf: correctedReadings())
            }
            keys.remove(at: index)
        }
        // Also try removing one accidental extra keystroke.
        for index in keys.indices {
            let removed = keys.remove(at: index)
            readings.removed.append(contentsOf: correctedReadings())
            keys.insert(removed, at: index)
        }
        return readings
    }

    static func readingWithLiteralPrefix(_ roman: String, finalize: Bool, reuseSecondN: Bool = false) -> (text: String, literalPrefix: String) {
        let converted = kana(roman, finalize: finalize, reuseSecondN: reuseSecondN)
        let consonants = roman.prefix { $0.asciiValue.map { (97...122).contains($0) } == true && !vowels.contains($0) }
        guard consonants.count >= 2 else { return (converted, "") }

        // Locate the first complete syllable. An impossible leading consonant sequence can be a literal acronym.
        var boundary = consonants.endIndex
        if let next = roman[boundary...].first, vowels.contains(next) {
            boundary = consonants.indices.first { index in
                let tail = roman[index...]
                return (1...tail.prefix(4).count).contains { syllables[String(tail.prefix($0))] != nil }
            } ?? boundary
        } else if roman[boundary...].first != nil, roman[boundary...].first != "'" {
            return (converted, "")
        }

        // Retain explicit Japanese n' / nn and a doubled consonant before a Japanese syllable.
        let suffix = roman[boundary...]
        if suffix.first == "'", roman[..<boundary].last == "n" {
            boundary = roman.index(before: boundary)
        } else if roman[..<boundary].hasSuffix("nn") {
            boundary = roman.index(boundary, offsetBy: -2)
        } else if let last = roman[..<boundary].last, last == suffix.first, last != "n" {
            boundary = roman.index(before: boundary)
        }
        let leading = roman[..<boundary]
        guard leading.count >= 2 else { return (converted, "") }

        let parsed = kana(String(leading), finalize: true)
        // One unconverted letter next to ん can be a missing vowel (znmenn -> 全面).
        guard parsed.filter({ $0.isASCII && $0.isLetter }).count >= 2 else { return (converted, "") }
        let incomplete = parsed.reversed().prefix { $0.asciiValue.map { (97...122).contains($0) } == true }
        let completed = parsed.dropLast(incomplete.count)
        let unfinished = String(incomplete.reversed())
        // sh, ts, sy and other valid romaji prefixes must stay eligible for typo correction.
        if !completed.contains(where: { $0.isASCII && $0.isLetter }),
           unfinished.isEmpty || syllables.keys.contains(where: { $0.hasPrefix(unfinished) }) {
            return (converted, "")
        }
        let prefix = String(leading)
        return (prefix + kana(String(roman[boundary...]), finalize: finalize, reuseSecondN: reuseSecondN), prefix)
    }

    static func kana(_ roman: String, finalize: Bool, reuseSecondN: Bool = false) -> String {
        var remaining = roman[...]
        var output = ""
        while let first = remaining.first {
            let next = remaining.dropFirst().first
            if first == "n" {
                if next == nil {
                    output += finalize ? "ん" : "n"
                    break
                }
                if next == "'" {
                    output += "ん"
                    remaining = remaining.dropFirst(2)
                    continue
                }
                if next == "n" {
                    // By default nn completes ん. The alternate reading reuses the second n.
                    let third = remaining.dropFirst(2).first
                    output += "ん"
                    let startsSyllable = third.map { vowels.contains($0) || $0 == "y" } == true
                    remaining = remaining.dropFirst(reuseSecondN && startsSyllable ? 1 : 2)
                    continue
                }
                if let next, !vowels.contains(next) && next != "y" {
                    output += "ん"
                    remaining.removeFirst()
                    continue
                }
            }
            if first == next && "bcdfghjklmpqrstvwxyz".contains(first) {
                output += "っ"
                remaining.removeFirst()
                continue
            }

            let match = (1...remaining.prefix(4).count).reversed().first {
                syllables[String(remaining.prefix($0))] != nil
            }
            if let match, let kana = syllables[String(remaining.prefix(match))] {
                output += kana
                remaining = remaining.dropFirst(match)
            } else {
                output.append(remaining.removeFirst())
            }
        }
        return output
    }
}
