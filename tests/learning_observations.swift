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
        case "record":
            // A single confirmation counts once for each distinct short key,
            // long key and preedit key even if the same selection is repeated.
            CandidateHistory.record([first, first, second, saturated, fresh])
            CandidateHistory.record([first])
            precondition(CandidateHistory.ranking(for: request, primary: "映る").first == "移る")
        case "forget":
            try CandidateHistory.forget([candidate])
            precondition(CandidateHistory.ranking(for: request, primary: "映る") == ["映る"])
        default:
            fatalError("Unknown test operation")
        }
    }
}
