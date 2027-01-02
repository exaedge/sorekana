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
        case "chronology":
            let rows = try CandidateHistory.historyEntries()
            precondition(rows.map(\.candidate.reading) == ["うつる", "けんとう", "はかる", "はやい"])
            let recent = CandidateHistory.HistoryEntry.ordered(rows, newestFirst: true)
            let oldest = CandidateHistory.HistoryEntry.ordered(rows, newestFirst: false)
            precondition(recent.map(\.candidate.reading) == ["けんとう", "うつる", "はやい", "はかる"])
            precondition(oldest.map(\.candidate.reading) == ["はやい", "うつる", "けんとう", "はかる"])
            precondition(recent[0].milliseconds == 1700000000123 && recent[1].milliseconds == 1700000000000)
            precondition(recent[2].milliseconds == nil && recent[2].day != nil && recent[3].day == nil)
        case "undo":
            precondition(try! CandidateHistory.lastLearning() == nil)
            CandidateHistory.record([first, first, second, saturated, fresh])
            let last = try CandidateHistory.lastLearning()!
            precondition(last.candidates.count == 5)
            precondition(try! CandidateHistory.undoLastLearning(last.id))
            precondition(try! !CandidateHistory.undoLastLearning(last.id))
            precondition(try! CandidateHistory.lastLearning() == nil)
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
        let phrase = LearnedCandidate(reading: "いったんだいじょうぶ", text: "いったん大丈夫")
        let kanji = LearnedCandidate(reading: phrase.reading, text: "一旦大丈夫")
        func flushDisplay() throws {
            _ = try CandidateHistory.entries()
            var ready = false
            DispatchQueue.main.async { ready = true }
            while !ready { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001)) }
        }
        func checkBoth(_ context: String, winner: Bool) throws {
            let request = ConversionRequest(prefix: "", reading: phrase.reading, context: context)
            // Force the competing spelling so model agreement cannot mask lost history.
            let ordinary = CandidateHistory.rankedConversion(for: request, primary: kanji.text)
            let live = CandidateHistory.rankedConversion(for: request, primary: phrase.reading)
            precondition(ordinary.hasLearnedPreference == winner)
            precondition(live.hasLearnedPreference == winner)
            let candidates = request.initialCandidates(ordinary.candidates, hasPreference: ordinary.hasLearnedPreference)
            precondition(candidates.first == (winner ? phrase.text : kanji.text))
            if winner { precondition(live.candidates.first == phrase.text) }
            try flushDisplay()
            precondition(CandidateHistory.livePreference(phrase.reading, context: context) == (winner ? phrase.text : nil))
        }
        learn(phrase, "", count: 1)
        try checkBoth("", winner: false)
        learn(phrase, "", count: 1)
        try checkBoth("", winner: true)
        let checkpoint = try CandidateHistory.lastLearning()!
        let learnedLive = LiveConversion()
        precondition(learnedLive.update(phrase.reading, context: { "" }) { _ in fatalError() } == phrase.text)
        learnedLive.reset()
        let restored = try CandidateHistory.undoLastLearning(checkpoint.id)
        precondition(restored)
        try checkBoth("", winner: false)
        let restoredLive = LiveConversion()
        precondition(restoredLive.update(phrase.reading, context: { "" }) { _ in } == phrase.reading)
        restoredLive.reset()
        learn(phrase, "", count: 1)
        try checkBoth("", winner: true)
        precondition(try! !CandidateHistory.undoLastLearning(checkpoint.id))
        try checkBoth("", winner: true)
        CandidateHistory.refreshPreeditReadings()
        _ = try CandidateHistory.entries()
        CandidateHistory.invalidatePreferences()
        try LocalConversion.saveSettings(["CandidateLearning": "disabled"])
        try checkBoth("", winner: false)
        learn(kanji, "", count: 2)
        _ = try CandidateHistory.entries() // Drain queued writes while learning is disabled.
        try LocalConversion.saveSettings(["CandidateLearning": "enabled"])
        CandidateHistory.refreshPreeditReadings()
        try checkBoth("", winner: true)
        learn(kanji, "", count: 2)
        try checkBoth("", winner: false)
        learn(phrase, "", count: 1)
        try checkBoth("", winner: false)
        learn(phrase, "", count: 1)
        try checkBoth("", winner: true)
        try checkBoth("では", winner: false)
        let live = LiveConversion()
        let stem = "いったんだいじょう"
        _ = live.update(stem, context: { nil }) { _ in fatalError("stale partial") }
        let result = live.update(phrase.reading, context: { "" }) { _ in fatalError("stale result") }
        precondition(result == phrase.text && live.exact(phrase.reading) == result)
        live.didDisplay(result)
        precondition(live.committing(phrase.reading, finalized: phrase.reading) == result)
        live.reset()
        _ = live.update(stem, context: { nil }) { _ in fatalError() }
        let other = live.update(phrase.reading, context: { "では" }) { _ in fatalError() }
        precondition(other == phrase.reading)
        live.reset()
        let expired = try CandidateHistory.lastLearning()!
        try CandidateHistory.forget([phrase, kanji])
        precondition(try! !CandidateHistory.undoLastLearning(expired.id))
        try flushDisplay()
        precondition(CandidateHistory.livePreference(phrase.reading, context: "") == nil)
        try CandidateHistory.forget([b])
        precondition(rank(first).first == a.text && !rank(first).contains(b.text))
        try CandidateHistory.forget([a])

        // A new document after login has no preceding line. Rebuild the
        // snapshot without relying on any same-field temporary preference.
        let persisted = LearnedCandidate(reading: "いったんだいじょうぶ", text: "いったん大丈夫")
        learn(persisted, "変換\n", count: 1)
        learn(persisted, "いったん大丈夫\n", count: 1)
        func restoredPreview(_ context: String) throws -> String {
            CandidateHistory.invalidatePreferences()
            CandidateHistory.refreshPreeditReadings()
            try flushDisplay()
            let live = LiveConversion()
            defer { live.reset() }
            return live.update(persisted.reading, context: { context }) { _ in fatalError("stale preview") }
        }
        let emptyDocument = ConversionRequest(prefix: "", reading: persisted.reading, context: "")
        precondition(CandidateHistory.ranking(for: emptyDocument, primary: "一旦大丈夫").first == persisted.text)
        precondition(try! restoredPreview("") == persisted.text)
        precondition(try! restoredPreview("他の行\n") == persisted.text)
        precondition(try! restoredPreview("では") == persisted.reading)
        learn(LearnedCandidate(reading: persisted.reading, text: "一旦大丈夫"), "別の段落\n")
        precondition(try! restoredPreview("") == persisted.reading)
        try CandidateHistory.forget([persisted, LearnedCandidate(reading: persisted.reading, text: "一旦大丈夫")])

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
