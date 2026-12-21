import Foundation

// Synthetic end-to-end conversion probe, using the same candidate pool, decision
// model, composition operations and normal model as the application.
private struct Fixture: Decodable {
    let partition: String
    let group: String
    let keys: String
    let context: String
    let expected: String
}
private struct Row: Encodable {
    let partition: String
    let group: String
    let first: String
    let candidates: [String]
    let preferred: [String]
    let correct: Bool
    let top5: Bool
    let available: Bool
    let primary_ms: Double
    let decision_ms: Double
}

@main
struct TypoIntegrationProbe {
    static func main() throws {
        guard let assets = ProcessInfo.processInfo.environment["LOCAL_IME_ASSETS"],
              FileManager.default.fileExists(atPath: assets + "/.synthetic-typo-fixture") else { fatalError("Synthetic fixture assets required") }
        LocalConversion.primaryQueue.sync { LocalConversion.preparePrimary(); TypoDecision.prepare() }
        while let line = readLine() {
            let fixture = try JSONDecoder().decode(Fixture.self, from: Data(line.utf8))
            var input = Composition()
            for key in fixture.keys { precondition(input.append(key)) }
            guard let request = input.beginConversion(context: { fixture.context }) else { fatalError("No conversion") }
            let start = DispatchTime.now().uptimeNanoseconds
            let result = try LocalConversion.primaryQueue.sync { () -> (LocalConversion.PrimaryResult?, [String], String?) in
                if let local = request.localCandidates { return (nil, local, nil) }
                let converted = try LocalConversion.primary(for: request)
                let ranked = CandidateHistory.ranking(for: request, primary: converted.primary.text)
                let alternate = converted.alternate.flatMap { ranked.contains($0) ? nil : $0 }
                return (converted.primary, Array(ranked.prefix(1)) + (alternate.map { [$0] } ?? []) + Array(ranked.dropFirst()), alternate)
            }
            let primary = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let decisionStart = DispatchTime.now().uptimeNanoseconds
            let pool = request.correctionPool(excluding: request.localCandidates == nil ? result.1 : Array(result.1.prefix(1)))
            let preferred = result.1.first.map { TypoDecision.preferred(context: request.context, original: $0, pool: pool) } ?? []
            let decision = Double(DispatchTime.now().uptimeNanoseconds - decisionStart) / 1_000_000
            if request.localCandidates != nil {
                var seen = Set(result.1.prefix(1))
                let rest = (preferred + Array(result.1.dropFirst()) + pool.candidates).filter { seen.insert($0).inserted }.prefix(30)
                precondition(input.finishConversion(request, candidates: Array(result.1.prefix(1)) + rest, preferredCorrections: preferred))
            } else {
                precondition(input.finishConversion(request, candidates: result.1, alternateCandidate: result.2, preferredCorrections: preferred))
                guard let candidate = result.0 else { fatalError("Missing primary") }
                let first = input.candidate
                let alternatives = try LocalConversion.alternatives(for: request.modelReading, context: request.context, after: candidate)
                _ = input.addAlternatives(alternatives, for: request)
                _ = input.addCorrections(request.correctionSuggestions() + pool.candidates, for: request, limit: 30)
                precondition(input.candidate == first)
            }
            precondition(Set(input.candidates).count == input.candidates.count)
            guard let first = input.candidate else { fatalError("No candidate") }
            let candidates = input.candidates
            if preferred.contains(first) {
                precondition(input.selectCandidate(first))
                precondition(input.choicesToLearn(.selected).isEmpty)
            }
            precondition(input.cancelConversion())
            precondition(!input.addCorrections(["試験"], for: request))
            let row = Row(partition: fixture.partition, group: fixture.group, first: first,
                          candidates: candidates, preferred: preferred, correct: first == fixture.expected,
                          top5: candidates.prefix(5).contains(fixture.expected), available: candidates.contains(fixture.expected),
                          primary_ms: primary, decision_ms: decision)
            print(String(decoding: try JSONEncoder().encode(row), as: UTF8.self))
        }
    }
}
