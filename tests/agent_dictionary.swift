import Foundation

// Test-only management and ranking probe. Production agents cannot approve their own submissions.
@main
struct AgentDictionaryProbe {
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let store = try AgentDictionaryStore()
        switch args[0] {
        case "learn-names":
            guard ProcessInfo.processInfo.environment["LOCAL_IME_ASSETS"] != nil,
                  CandidateHistory.isEnabled else { throw DictionaryFailure("isolated_learning_required") }
            func check(_ keys: String, _ context: String, _ primary: String, _ name: String,
                       expected: String, learn: Bool = false) throws {
                var input = Composition()
                for key in keys {
                    if key == "?" { precondition(input.appendTrailingSymbol("？")) }
                    else { precondition(input.append(key)) }
                }
                let request = input.beginConversion(context: { context })!
                let history = CandidateHistory.rankedConversion(for: request, primary: primary,
                                                                isRegistered: AgentDictionaryStore.isRegistered)
                let result = AgentDictionaryStore.rank(reading: request.reading, context: request.context,
                                                       ordinary: history.candidates, learned: history.hasLearnedPreference)
                let words = request.initialCandidates(result.candidates, hasPreference: result.hasPreference)
                precondition(input.finishConversion(request, candidates: words, registered: result.registered))
                precondition(input.markedText == expected, "unexpected conversion for synthetic case: "+input.markedText)
                if learn {
                    precondition(input.selectCandidate(name))
                    precondition(input.choiceToPreferOnce(.selected) == nil)
                    let choices = input.choicesToLearn(.selected)
                    precondition(choices.count == 1 && choices[0].candidate.text == name)
                    CandidateHistory.record(choices)
                }
            }
            for (keys, reading, context, primary, name) in [
                ("ekusaejji", "えくさえっじ", "開発元の", "エクサエッジ", "ExaEdge"),
                ("sorekana", "それかな", "入力ソフトの", "それかな", "Sorekana"),
                ("koaemueru", "こあえむえる", "推論には", "コアML", "Core ML")
            ] {
                for _ in 0..<2 { try check(keys, context, primary, name, expected: primary, learn: true) }
                try check(keys, context, primary, name, expected: name)
                try check(keys, "別の" + context.suffix(3), primary, name, expected: primary)
                try check(keys, "", primary, name, expected: primary)
                if name == "Sorekana" {
                    for _ in 0..<2 { try check(keys, "", primary, name, expected: primary, learn: true) }
                    for left in ["", "じゃあ", "探していたのは"] {
                        try check("sorekana?", left, primary, name, expected: "それかな？")
                    }
                }
                try store.exclude(args[1], reading: reading, surface: name, excluded: true)
                try check(keys, context, primary, name, expected: primary)
            }
            print("passed")
        case "approve":
            let result = try store.apply(args[1], manually: true, automatic: args[2] == "true")
            print(result["status"] as? String ?? "")
        case "reject":
            try store.reject(args[1])
        case "exclude":
            try store.exclude(args[1], reading: args[2], surface: args[3], excluded: args[4] == "true")
        case "rollback":
            try store.rollback(args[1])
        case "delete":
            try store.delete(args[1])
        case "policy":
            try store.setPolicy(args[1], enabled: args[2] == "true", automatic: args[3] == "true")
        case "rank", "measure":
            let ordinary = args[3].isEmpty ? [] : [args[3]]
            let learned = args[4] == "true"
            if args[0] == "rank" {
                let result = AgentDictionaryStore.rank(reading: args[1], context: args[2], ordinary: ordinary, learned: learned)
                print(try AgentDictionarySnapshot.encoded(result.candidates))
            } else {
                var samples: [Double] = []
                for _ in 0..<101 {
                    let start = ProcessInfo.processInfo.systemUptime
                    _ = AgentDictionaryStore.rank(reading: args[1], context: args[2], ordinary: ordinary, learned: learned)
                    samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                }
                samples.sort()
                print(try AgentDictionarySnapshot.encoded(["p50_ms": samples[50], "p95_ms": samples[95]]))
            }
        default: throw DictionaryFailure("unknown_test_command")
        }
    }
}
