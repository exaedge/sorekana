import Foundation

struct CandidateReportPrompt {
    struct Location: Equatable {
        let offset: Int
        let reading: String
        let context: String
    }

    private var location: Location?
    private var startedAt: TimeInterval = 0
    private var cancellations = 0
    private var offered = false
    private var request: UUID?
    private var presented = false
    private(set) var visible = false

    mutating func begin(_ request: UUID, at location: Location, now: TimeInterval) {
        if self.location != location || now - startedAt >= 60 {
            self = Self()
            self.location = location
            startedAt = now
        }
        self.request = request
        presented = false
        visible = false
    }

    mutating func present(_ request: UUID, now: TimeInterval) -> Bool {
        guard self.request == request else { return false }
        presented = true
        guard !offered, cancellations >= 2, now - startedAt < 60 else { return false }
        offered = true
        visible = true
        return true
    }

    mutating func cancel(_ request: UUID?) {
        if let request, self.request == request, presented { cancellations += 1 }
        self.request = nil
        presented = false
        visible = false
    }
}

struct CandidateReport: Codable, Identifiable {
    var id = UUID()
    var createdAt = Date()
    let reading: String
    var expected = ""
    var leftContext = ""
    var exportedAt: Date?

    var isExported: Bool { !expected.isEmpty && exportedAt != nil }

    func hasSameContent(as other: CandidateReport) -> Bool {
        id == other.id && reading == other.reading && expected == other.expected && leftContext == other.leftContext
    }
}

enum CandidateReports {
    static let isAvailable = true
    static let promptSetting = "CandidateReportPrompts"
    static let maximumCount = 1_000

    enum StoreError: Error { case limitReached }

    struct ExportResult {
        let written: Int
        let marked: Int
    }

    private struct ExportedExample: Encodable {
        let reading: String
        let expected: String
        let leftContext: String?
    }

    static func create(reading: String) throws {
        guard try reportFiles().count < maximumCount else { throw StoreError.limitReached }
        try save(CandidateReport(reading: reading))
    }

    static func all() throws -> [CandidateReport] {
        let decoder = JSONDecoder()
        return try reportFiles()
            .map { try decoder.decode(CandidateReport.self, from: Data(contentsOf: $0)) }
            .sorted { ($0.createdAt, $0.id.uuidString) > ($1.createdAt, $1.id.uuidString) }
    }

    static func save(_ report: CandidateReport) throws {
        let url = try file(for: report)
        var updated = report
        updated.exportedAt = nil
        if FileManager.default.fileExists(atPath: url.path) {
            let current = try JSONDecoder().decode(CandidateReport.self, from: Data(contentsOf: url))
            if current.hasSameContent(as: report) { updated.exportedAt = current.exportedAt }
        }
        try persist(updated, to: url)
    }

    static func delete(_ report: CandidateReport) throws {
        try FileManager.default.removeItem(at: file(for: report))
    }

    static func export(_ reports: [CandidateReport], to destination: URL) throws -> ExportResult {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var bytes = Data()
        let completed = reports.filter { !$0.expected.isEmpty }
        for report in completed {
            let example = ExportedExample(reading: report.reading, expected: report.expected,
                                          leftContext: report.leftContext.isEmpty ? nil : report.leftContext)
            try bytes.append(encoder.encode(example))
            bytes.append(0x0A)
        }
        try bytes.write(to: destination, options: .atomic)
        let exportedAt = Date()
        var marked = 0
        for report in completed {
            do {
                let url = try file(for: report)
                var current = try JSONDecoder().decode(CandidateReport.self, from: Data(contentsOf: url))
                guard current.hasSameContent(as: report) else { continue }
                current.exportedAt = exportedAt
                try persist(current, to: url)
                marked += 1
            } catch {
                // The export is already saved. An unmarked draft must remain available.
                continue
            }
        }
        return ExportResult(written: completed.count, marked: marked)
    }

    static func deleteExported(_ reports: [CandidateReport]) -> Int {
        var deleted = 0
        for report in reports where report.isExported {
            do {
                let url = try file(for: report)
                let current = try JSONDecoder().decode(CandidateReport.self, from: Data(contentsOf: url))
                guard current.isExported, current.exportedAt == report.exportedAt,
                      current.hasSameContent(as: report) else { continue }
                try FileManager.default.removeItem(at: url)
                deleted += 1
            } catch {
                continue
            }
        }
        return deleted
    }

    private static func persist(_ report: CandidateReport, to url: URL) throws {
        try JSONEncoder().encode(report).write(to: url, options: .atomic)
    }

    private static func reportFiles() throws -> [URL] {
        let files = try FileManager.default.contentsOfDirectory(at: directory(), includingPropertiesForKeys: nil,
                                                                 options: .skipsHiddenFiles)
        return files.filter { $0.pathExtension == "json" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
    }

    private static func file(for report: CandidateReport) throws -> URL {
        try directory().appendingPathComponent(report.id.uuidString).appendingPathExtension("json")
    }

    private static func directory() throws -> URL {
        let location = try LocalConversion.assetDirectory().appendingPathComponent("reports", isDirectory: true)
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return location
    }
}
