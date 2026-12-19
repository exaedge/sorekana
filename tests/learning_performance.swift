import Darwin
import Foundation

private struct Result: Encodable {
    let samples: [String: [Double]]
    let peakRSSBytes: Int64
}

@main
struct LearningPerformance {
    // Waiting for ranking drains CandidateHistory's serial queue. Publication
    // is asynchronous on main, so drain that separately before the next sample.
    private static let request = ConversionRequest(prefix: "", reading: "うつる", context: "次の席に")
    private static let hot = ConversionRequest(prefix: "", reading: "けんとう", context: "合成")
    private static let deletionRequest = ConversionRequest(prefix: "", reading: "しんよう", context: "削除試験")

    private static func rank() {
        precondition(CandidateHistory.ranking(for: request, primary: "映る").first == "移る")
    }

    private static func drainMain() {
        var complete = false
        DispatchQueue.main.async { complete = true }
        while !complete {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001))
        }
    }

    private static func measure(_ operation: () throws -> Void) rethrows -> Double {
        let started = DispatchTime.now().uptimeNanoseconds
        try operation()
        return Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
    }

    static func main() throws {
        // The runner creates a fresh directory and sets LOCAL_IME_ASSETS.
        guard let path = ProcessInfo.processInfo.environment["LOCAL_IME_ASSETS"],
              FileManager.default.fileExists(atPath: path + "/.synthetic-learning-fixture") else {
            fatalError("A synthetic fixture is required")
        }
        guard CommandLine.arguments.count == 2 else { fatalError("Specify initialize or sample count") }
        if CommandLine.arguments[1] == "initialize" {
            _ = try CandidateHistory.entries()
            return
        }
        let count = Int(CommandLine.arguments[1])!
        precondition(count >= 5)
        let learned = CandidateSelection(candidate: LearnedCandidate(reading: "うつる", text: "移る"), context: "次の席に")
        let preedit = CandidateSelection(candidate: LearnedCandidate(reading: "しんにょう", text: "心尿"),
                                         context: "合成左文脈", preeditKeys: "shinnyou")
        let deletion = CandidateSelection(candidate: LearnedCandidate(reading: "しんよう", text: "信用"),
                                          context: "削除試験", preeditKeys: "shinnyou")

        CandidateHistory.refreshPreeditReadings()
        rank()
        drainMain()
        precondition(CandidateHistory.preeditReading(for: "shinnyou", context: { "合成左文脈" }) == "しんにょう")
        precondition(CandidateHistory.ranking(for: ConversionRequest(prefix: "", reading: "うつる", context: "画面に"),
                                              primary: "映る").first == "映る")
        var samples: [String: [Double]] = [:]

        for _ in 0..<count {
            samples["ranking_idle", default: []].append(measure { rank() })
            samples["ranking_hot_reading", default: []].append(measure {
                precondition(!CandidateHistory.ranking(for: hot, primary: "検討").isEmpty)
            })
            samples["preedit_lookup", default: []].append(measure {
                for _ in 0..<100 {
                    precondition(CandidateHistory.preeditReading(for: "shinnyou", context: { "合成左文脈" }) == "しんにょう")
                }
            } / 100)

            samples["focus_refresh_then_rank", default: []].append(measure {
                CandidateHistory.refreshPreeditReadings()
                rank()
            })
            drainMain()
            CandidateHistory.refreshPreeditReadings()
            Thread.sleep(forTimeInterval: 0.08)
            samples["ranking_after_80ms", default: []].append(measure { rank() })
            drainMain()
            samples["record_then_rank", default: []].append(measure {
                CandidateHistory.record([learned])
                rank()
            })
            samples["record_preedit_then_rank", default: []].append(measure {
                CandidateHistory.record([preedit])
                rank()
            })
            drainMain()
        }

        // These two operations are explicitly user initiated and more costly.
        for _ in 0..<5 {
            samples["history_list", default: []].append(try measure {
                let entries = try CandidateHistory.entries()
                precondition(entries.contains(learned.candidate))
            })
            samples["three_focus_refreshes_then_rank", default: []].append(measure {
                for _ in 0..<3 { CandidateHistory.refreshPreeditReadings() }
                rank()
            })
            drainMain()
            CandidateHistory.record([deletion])
            CandidateHistory.record([deletion])
            rank()
            drainMain()
            precondition(CandidateHistory.ranking(for: deletionRequest, primary: "信陽").first == "信用")
            precondition(CandidateHistory.preeditReading(for: "shinnyou", context: { "削除試験" }) == "しんよう")
            samples["forget_and_publish", default: []].append(try measure {
                try CandidateHistory.forget([deletion.candidate])
            })
            drainMain()
            precondition(CandidateHistory.ranking(for: deletionRequest, primary: "信陽") == ["信陽"])
            precondition(CandidateHistory.preeditReading(for: "shinnyou", context: { "削除試験" }) == nil)
        }
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0)
        let data = try JSONEncoder().encode(Result(samples: samples, peakRSSBytes: Int64(usage.ru_maxrss)))
        print(String(decoding: data, as: UTF8.self))
    }
}
