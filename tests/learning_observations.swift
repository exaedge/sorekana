import Foundation

@main
struct LearningObservations {
    static func main() throws {
        guard let path = ProcessInfo.processInfo.environment["LOCAL_IME_ASSETS"],
              FileManager.default.fileExists(atPath: path + "/.synthetic-learning-fixture"),
              CommandLine.arguments.count == 2 else { fatalError("A synthetic fixture is required") }

        let candidate = LearnedCandidate(reading: "うつる", text: "移る")
        let first = CandidateSelection(candidate: candidate, context: "病院では患者が次の席に", preeditKeys: "utsuru")
        let second = CandidateSelection(candidate: candidate, context: "映画館では観客が次の席に", preeditKeys: "utsuru")
        let saturated = CandidateSelection(candidate: LearnedCandidate(reading: "はやい", text: "早い"), context: "朝の予定")
        let fresh = CandidateSelection(candidate: LearnedCandidate(reading: "けんとう", text: "拳闘"), context: "試合では")
        let request = ConversionRequest(prefix: "", reading: candidate.reading, context: first.context)
        switch CommandLine.arguments[1] {
        case "initialize":
            let entries = try CandidateHistory.entries()
            precondition(entries.contains(candidate))
            precondition(CandidateHistory.ranking(for: request, primary: "映る").first == "移る")
            CandidateHistory.refreshPreeditReadings()
            _ = CandidateHistory.ranking(for: request, primary: "映る")
            var published = false
            DispatchQueue.main.async { published = true }
            while !published { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001)) }
            precondition(CandidateHistory.preeditReading(for: "utsuru", context: { "前の行\n" + first.context }) == "うつる")
        case "record":
            // A single confirmation counts once for each distinct short key,
            // long key and preedit key even if the same selection is repeated.
            CandidateHistory.record([first, first, second, saturated, fresh])
            CandidateHistory.record([first])
            precondition(CandidateHistory.ranking(for: request, primary: "映る").first == "移る")
        case "forget":
            try CandidateHistory.forget([candidate])
            precondition(CandidateHistory.ranking(for: request, primary: "映る") == ["映る"])
        case "ranking":
            try verifyContextRanking()
        default:
            fatalError("Unknown test operation")
        }
    }

    private static func verifyContextRanking() throws {
        let a = LearnedCandidate(reading: "こうせい", text: "構成")
        let b = LearnedCandidate(reading: a.reading, text: "校正")
        let c = LearnedCandidate(reading: a.reading, text: "公正")
        let first = "資料の全体について"
        let second = "原稿の誤字について"
        let novel = "契約の条件について"
        func learn(_ candidate: LearnedCandidate, _ context: String, count: Int = 2) {
            for _ in 0..<count {
                let choice = CandidateSelection(candidate: candidate, context: context)
                CandidateHistory.record([choice, choice])
            }
        }
        func rank(_ context: String) -> [String] {
            CandidateHistory.ranking(for: ConversionRequest(prefix: "", reading: a.reading, context: context), primary: c.text)
        }
        learn(a, first)
        precondition(rank(first).first == a.text)
        precondition(rank(novel).first == a.text) // Unique short fallback.
        // Learning must be distinguishable even when the model already agrees.
        let matching = CandidateHistory.rankedConversion(
            for: ConversionRequest(prefix: "", reading: a.reading, context: first), primary: a.text)
        let fallback = CandidateHistory.rankedConversion(
            for: ConversionRequest(prefix: "", reading: a.reading, context: novel), primary: a.text)
        precondition(matching.candidates.first == a.text && matching.hasLearnedPreference)
        precondition(fallback.candidates.first == a.text && fallback.hasLearnedPreference)
        learn(b, second, count: 8)
        precondition(rank(first).first == a.text) // Stronger short history must not win.
        precondition(rank(second).first == b.text)
        precondition(rank(novel).first == c.text && Set(rank(novel)).isSuperset(of: [a.text, b.text]))
        precondition(rank("無関係な左文脈").first == c.text)
        learn(b, first)
        precondition(rank(first).first == c.text) // Ambiguous exact context.
        let ambiguous = CandidateHistory.rankedConversion(
            for: ConversionRequest(prefix: "", reading: a.reading, context: first), primary: c.text)
        precondition(!ambiguous.hasLearnedPreference)
        try CandidateHistory.forget([b])
        precondition(rank(first).first == a.text && !rank(first).contains(b.text))
        try CandidateHistory.forget([a])

        let acrossFirst = "全体の資料を確認\n"
        let acrossSecond = "原稿の誤字を確認\n"
        learn(a, acrossFirst)
        learn(b, acrossSecond)
        precondition(rank(acrossFirst).first == a.text && rank(acrossSecond).first == b.text)
        precondition(rank("別の条件を確認\n").first == c.text)
        let blankLine = "原稿の言葉\n\n本文"
        learn(b, blankLine)
        precondition(rank(blankLine).first == b.text)
        precondition(rank("新しい段落\n本文").first == b.text) // Same-line short fallback.
        try CandidateHistory.forget([a, b])
    }
}
