import Foundation

private struct Fixture: Codable {
    let group: String
    let partition: String
    let keys: String
    let context: String
    let expected: String
}

private struct Result: Encodable {
    let fixture: Fixture
    let reading: String
    let candidates: [String]
    let corrections: [String]
    let literal: String?
}

@main
struct TypoDecisionProbe {
    static func main() throws {
        guard let assets = ProcessInfo.processInfo.environment["LOCAL_IME_ASSETS"],
              FileManager.default.fileExists(atPath: assets + "/.synthetic-typo-fixture") else {
            fatalError("An isolated synthetic fixture is required")
        }
        while let line = readLine() {
            let fixture = try JSONDecoder().decode(Fixture.self, from: Data(line.utf8))
            var composition = Composition()
            for key in fixture.keys { precondition(composition.append(key)) }
            guard let request = composition.beginConversion(context: { fixture.context }) else {
                fatalError("No conversion request for synthetic fixture")
            }
            let corrections = request.correctionSuggestions()
            if let local = request.localCandidates {
                precondition(composition.finishConversion(request, candidates: local))
            } else {
                let result = try LocalConversion.primaryQueue.sync { try LocalConversion.primary(for: request) }
                precondition(composition.finishConversion(request, candidates: [result.primary.text],
                                                          alternateCandidate: result.alternate))
                _ = composition.addCorrections(corrections, for: request)
                let alternatives = try LocalConversion.alternatives(for: request.modelReading, context: request.context,
                                                                     after: result.primary)
                _ = composition.addAlternatives(alternatives, for: request)
            }
            let result = Result(fixture: fixture, reading: request.reading, candidates: composition.candidates,
                                corrections: corrections, literal: request.latin?.text)
            print(String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
        }
    }
}
