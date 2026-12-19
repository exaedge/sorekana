import Darwin
import Foundation

private struct Training: Decodable {
    let reading: String
    let expected: String
    let context: String
    let uses: Int
}

private struct Question: Decodable {
    let id: String
    let reading: String
    let context: String
    let primary: [String: String]
}

private struct Fixture: Decodable {
    let training: [Training]
    let questions: [Question]
    let hotContext: String
}

private struct Result: Encodable {
    let ranks: [String: [String: [String]]]
    let samples: [String: [Double]]
    let peakRSSBytes: Int64
}

@main
struct LearningContext {
    private static func measure(_ operation: () -> Void) -> Double {
        let started = DispatchTime.now().uptimeNanoseconds
        operation()
        return Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
    }

    static func main() throws {
        guard let path = ProcessInfo.processInfo.environment["LOCAL_IME_ASSETS"],
              FileManager.default.fileExists(atPath: path + "/.synthetic-learning-fixture"),
              CommandLine.arguments.count == 2 else { fatalError("A synthetic fixture is required") }
        if CommandLine.arguments[1] == "initialize" {
            _ = try CandidateHistory.entries()
            return
        }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(
            fileURLWithPath: CommandLine.arguments[1])))
        let training = fixture.training
        for round in 0..<training.map(\.uses).max()! {
            let choices = training.filter { round < $0.uses }.map {
                CandidateSelection(candidate: LearnedCandidate(reading: $0.reading, text: $0.expected), context: $0.context)
            }
            CandidateHistory.record(choices)
        }
        let hot = ConversionRequest(prefix: "", reading: "けんとう", context: fixture.hotContext)
        _ = CandidateHistory.ranking(for: hot, primary: "検討") // Drain learning queue.
        let entries = try CandidateHistory.entries()
        precondition(training.allSatisfy { item in
            entries.contains(LearnedCandidate(reading: item.reading, text: item.expected))
        })
        var ranks: [String: [String: [String]]] = [:]
        var samples: [String: [Double]] = [:]
        for question in fixture.questions {
            let request = ConversionRequest(prefix: "", reading: question.reading, context: question.context)
            for (model, primary) in question.primary {
                ranks[question.id, default: [:]][model] = CandidateHistory.ranking(for: request, primary: primary)
            }
        }
        let model = "kanakanji-edge-33m"
        for _ in 0..<5 {
            for question in fixture.questions {
                let request = ConversionRequest(prefix: "", reading: question.reading, context: question.context)
                let primary = question.primary[model]!
                samples["ranking", default: []].append(measure {
                    precondition(!CandidateHistory.ranking(for: request, primary: primary).isEmpty)
                })
            }
        }
        for _ in 0..<100 {
            samples["ranking_hot", default: []].append(measure {
                precondition(!CandidateHistory.ranking(for: hot, primary: "検討").isEmpty)
            })
        }
        let choice = CandidateSelection(candidate: LearnedCandidate(reading: training[0].reading, text: training[0].expected),
                                        context: training[0].context)
        let request = ConversionRequest(prefix: "", reading: choice.candidate.reading, context: choice.context)
        for _ in 0..<20 {
            samples["record_then_rank", default: []].append(measure {
                CandidateHistory.record([choice])
                _ = CandidateHistory.ranking(for: request, primary: choice.candidate.text)
            })
        }
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0)
        let data = try JSONEncoder().encode(Result(ranks: ranks, samples: samples, peakRSSBytes: Int64(usage.ru_maxrss)))
        print(String(decoding: data, as: UTF8.self))
    }
}
