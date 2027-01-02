import CryptoKit
import Foundation
import SQLite3

struct LearnedCandidate: Hashable {
    let reading: String
    let text: String
}

struct CandidateSelection: Equatable {
    let candidate: LearnedCandidate
    let context: String
    var preeditKeys: String? = nil
}

enum CandidateHistory {
    struct Ranking {
        let candidates: [String]
        let hasLearnedPreference: Bool
    }

    private static let queue = DispatchQueue(label: "Local-IME.candidate-history", qos: .userInitiated)
    private static var database: Database?
    private static let preeditChanged = Notification.Name("com.exaedge.inputmethod.local-ime.preedit-learning-changed")
    // Published on the main queue. Typing never waits for the history database.
    private static var preeditSnapshot: (key: SymmetricKey, readings: [String: [String: String]])?

    private struct LiveContext: Hashable {
        let short: String
        let long: String? // nil denotes a short match. "" is an exact document start.
    }

    private typealias LiveMatches = [LiveContext: String]
    // Main-queue cutoff: older reads must not repopulate a cleared snapshot.
    private static var invalidatedAt = DispatchTime(uptimeNanoseconds: 0)
    private static var liveKey: SymmetricKey?
    private static var liveChoices: [String: LiveMatches] = [:]

    static func livePreference(_ reading: String, context: String) -> String? {
        guard let key = liveKey, let choices = liveChoices[reading] else { return nil }
        let match = LiveContext(short: contextKey3(context, using: key), long: contextKey8(context, using: key))
        return choices[match] ?? choices[LiveContext(short: match.short, long: nil)]
    }

    private static func hasLead(_ counts: [Int]) -> Bool {
        counts.count == 1 || (counts.count > 1 && counts[0] >= counts[1] + 2)
    }

    // Run on the history queue. Only repeatable Japanese spellings
    // can bypass the decoder; dictionary registrations need a fresh check.
    private static func publishLiveChoices(for readings: Set<String>? = nil) {
        let started = DispatchTime.now()
        let database = isEnabled ? try? openDatabase() : nil
        let updates = try? database?.liveMatches(for: readings)
        let key = database?.key
        DispatchQueue.main.async {
            guard started >= invalidatedAt else { return }
            guard let updates, let key else {
                liveKey = nil
                liveChoices.removeAll()
                return
            }
            liveKey = key
            if let readings {
                for reading in readings { liveChoices[reading] = updates[reading] }
            } else {
                liveChoices = updates
            }
        }
    }

    static func canLearn(_ request: ConversionRequest) -> Bool {
        request.localCandidates == nil && canLearn(request.reading)
    }

    static func canLearn(_ reading: String) -> Bool {
        (1...16).contains(reading.count) && reading.unicodeScalars.allSatisfy {
            (0x3041...0x3096).contains($0.value) || $0.value == 0x30FC
        }
    }

    // Only registered product spellings may extend the Japanese learning alphabet.
    static func isLatinName(_ text: String) -> Bool {
        text.utf8.contains { (65...90).contains($0) || (97...122).contains($0) }
    }

    static func candidate(_ text: String, for request: ConversionRequest, reading: String,
                          registered: Set<String> = []) -> LearnedCandidate? {
        guard request.localCandidates == nil, canLearn(reading), (1...24).contains(text.count), request.latin?.text != text else { return nil }
        if isLatinName(text) {
            guard registered.contains(text), text.utf8.allSatisfy({ byte in
                switch byte {
                case 32, 48...57, 65...90, 97...122: return true
                default: return false
                }
            }) else { return nil }
            return LearnedCandidate(reading: reading, text: text)
        }
        guard text.unicodeScalars.allSatisfy({ scalar in
                  switch scalar.value {
                  case 0x3005, 0x3007, 0x3041...0x3096, 0x30A1...0x30FA, 0x30FC, 0x3400...0x4DBF,
                       0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: return true
                  default: return false
                  }
              }) else { return nil }
        return LearnedCandidate(reading: reading, text: text)
    }

    struct LastLearning: Codable {
        let id: UUID
        let readings: [String]
        let candidates: [String]
    }

    // Accessed only on the history queue. Retain touched rows, never the surrounding text.
    private static var undo: (summary: LastLearning, version: Int64, rows: [HistoryRow])?
    private(set) static var preferenceGeneration = 0

    static func lastLearning() throws -> LastLearning? {
        try queue.sync {
            guard let undo else { return nil }
            guard try openDatabase().dataVersion() == undo.version else {
                self.undo = nil
                return nil
            }
            return undo.summary
        }
    }

    static func undoLastLearning(_ id: UUID) throws -> Bool {
        try queue.sync {
            guard let undo, undo.summary.id == id else { return false }
            let database = try openDatabase()
            var restored = false
            try database.transaction {
                // Settings and older IMEs can delete entries through another connection.
                guard try database.dataVersion() == undo.version else { return }
                for row in undo.rows.reversed() { try row.restore(in: database) }
                restored = true
            }
            self.undo = nil
            if restored {
                publishLiveChoices(for: Set(undo.summary.readings))
                publishPreeditReadings()
            }
            return restored
        }
    }

    static func record(_ choices: [CandidateSelection]) {
        guard !choices.isEmpty else { return }
        let milliseconds = Int64(Date().timeIntervalSince1970 * 1000)
        let day = String(milliseconds / 86_400_000)
        queue.async {
            guard isEnabled, let database = try? openDatabase() else { return }
            do {
                var rows: [HistoryRow] = []
                var version: Int64 = 0
                try database.transaction {
                    version = try database.dataVersion()
                    var seen: Set<[String]> = []
                    var seenLong: Set<[String]> = []
                    var seenPreedit: Set<[String]> = []
                    for choice in choices {
                        let reading = choice.candidate.reading
                        let text = choice.candidate.text
                        let key = [reading, text, database.contextKey(choice.context)]
                        if seen.insert(key).inserted {
                            rows.append(try HistoryRow(.short, key, in: database))
                            try database.run("""
                                INSERT INTO choices (reading, candidate, context, uses, observed_uses, first_observed_day, last_used_day, last_used_ms)
                                VALUES (?, ?, ?, 1, 1, ?4, ?4, ?5)
                                ON CONFLICT (reading, candidate, context) DO UPDATE SET
                                    uses = MIN(uses + 1, 10000), observed_uses = observed_uses + 1,
                                    first_observed_day = MIN(COALESCE(first_observed_day, excluded.first_observed_day), excluded.first_observed_day),
                                    last_used_day = MAX(COALESCE(last_used_day, excluded.last_used_day), excluded.last_used_day),
                                    last_used_ms = MAX(COALESCE(last_used_ms, excluded.last_used_ms), excluded.last_used_ms)
                                """, bindings: key + [day, String(milliseconds)])
                        }
                        let longKey = key + [database.contextKey8(choice.context)]
                        if seenLong.insert(longKey).inserted {
                            rows.append(try HistoryRow(.long, longKey, in: database))
                            try database.run("""
                                INSERT INTO choice_contexts8 (reading, candidate, context3, context8, uses, first_observed_day, last_used_day)
                                VALUES (?, ?, ?, ?, 1, ?5, ?5)
                                ON CONFLICT (reading, candidate, context3, context8) DO UPDATE SET
                                    uses = uses + 1,
                                    first_observed_day = MIN(first_observed_day, excluded.first_observed_day),
                                    last_used_day = MAX(last_used_day, excluded.last_used_day)
                                """, bindings: longKey + [day])
                        }
                        if let keys = choice.preeditKeys, !isLatinName(text) {
                            let binding = [keys, preeditContextKey(choice.context, using: database.key), reading, text]
                            guard seenPreedit.insert(binding).inserted else { continue }
                            rows.append(try HistoryRow(.preedit, binding, in: database))
                            try database.run("""
                                INSERT INTO preedit_choices (keys, context, reading, candidate, uses, observed_uses, first_observed_day, last_used_day)
                                VALUES (?, ?, ?, ?, 1, 1, ?5, ?5)
                                ON CONFLICT (keys, context, reading, candidate) DO UPDATE SET
                                    uses = MIN(uses + 1, 10000), observed_uses = observed_uses + 1,
                                    first_observed_day = MIN(COALESCE(first_observed_day, excluded.first_observed_day), excluded.first_observed_day),
                                    last_used_day = MAX(COALESCE(last_used_day, excluded.last_used_day), excluded.last_used_day)
                                """, bindings: binding + [day])
                        }
                    }
                }
                let summary = LastLearning(id: UUID(), readings: choices.map(\.candidate.reading),
                                           candidates: choices.map(\.candidate.text))
                undo = (summary, version, rows)
                publishLiveChoices(for: Set(choices.map(\.candidate.reading)))
                if choices.contains(where: { $0.preeditKeys != nil }) { publishPreeditReadings() }
            } catch {
                return
            }
        }
    }

    static func preeditReading(for keys: String, context: () -> String?) -> String? {
        guard let snapshot = preeditSnapshot, let readings = snapshot.readings[keys],
              let context = context() else { return nil }
        return readings[preeditContextKey(context, using: snapshot.key)]
    }

    static func invalidatePreferences() {
        preferenceGeneration &+= 1
        invalidatedAt = .now()
        liveKey = nil
        liveChoices.removeAll()
        preeditSnapshot = nil
    }

    static func observePreeditChanges() {
        _ = DistributedNotificationCenter.default().addObserver(forName: preeditChanged, object: nil, queue: .main) { _ in
            invalidatePreferences()
            refreshPreeditReadings()
        }
        refreshPreeditReadings()
    }

    static func notifyPreeditChange() {
        DistributedNotificationCenter.default().postNotificationName(preeditChanged, object: nil, userInfo: nil,
                                                                      deliverImmediately: true)
    }

    static func refreshPreeditReadings() {
        queue.async {
            publishLiveChoices()
            publishPreeditReadings()
        }
    }

    private static func publishPreeditReadings() {
        let started = DispatchTime.now()
        var snapshot: (SymmetricKey, [String: [String: String]])?
        if isEnabled, let database = try? openDatabase(), let readings = try? database.preeditReadings() {
            snapshot = (database.key, readings)
        }
        let updated = snapshot
        DispatchQueue.main.async {
            if started >= invalidatedAt { preeditSnapshot = updated }
        }
    }

    private static func preeditContextKey(_ context: String, using key: SymmetricKey) -> String {
        // Keep legacy preedit keys compatible with the previous same-line context.
        let line = context.components(separatedBy: .newlines).last ?? ""
        let normalized = String(line.unicodeScalars.suffix(64)).precomposedStringWithCanonicalMapping
        let digest = HMAC<SHA256>.authenticationCode(for: Data(normalized.utf8), using: key)
        return Data(digest).base64EncodedString()
    }

    static func contextKey3(_ context: String, using key: SymmetricKey) -> String {
        let line = context.components(separatedBy: .newlines).last ?? ""
        let ending = line.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines).suffix(3)
        guard !ending.isEmpty else { return "" }
        return Data(HMAC<SHA256>.authenticationCode(for: Data(ending.utf8), using: key)).base64EncodedString()
    }

    static func contextKey8(_ context: String, using key: SymmetricKey) -> String {
        let ending = context.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespaces).suffix(8)
        guard !ending.isEmpty else { return "" }
        return Data(HMAC<SHA256>.authenticationCode(for: Data(ending.utf8), using: key)).base64EncodedString()
    }

    static func ranking(for request: ConversionRequest, primary: String) -> [String] {
        rankedConversion(for: request, primary: primary).candidates
    }

    static func rankedConversion(for request: ConversionRequest, primary: String,
                                 isRegistered: (String, String) -> Bool = { _, _ in false }) -> Ranking {
        let unlearned = Ranking(candidates: [primary], hasLearnedPreference: false)
        guard canLearn(request) else { return unlearned }
        return queue.sync {
            guard isEnabled, let database = try? openDatabase() else { return unlearned }
            let context3 = database.contextKey(request.context)
            let context8 = database.contextKey8(request.context)
            var exact: [String] = []
            var exactUses: [Int] = []
            var fallback: [String] = []
            var other: [String] = []
            do {
                try database.run("""
                    WITH long_matches AS (
                        SELECT candidate, uses FROM choice_contexts8
                        WHERE reading = ?1 AND context3 = ?2 AND context8 = ?3 AND uses >= 2
                    )
                    SELECT candidate, candidate IN (SELECT candidate FROM long_matches) AS exact,
                           MAX(CASE WHEN context = ?2 THEN 1 ELSE 0 END) AS matching,
                           COALESCE((SELECT uses FROM long_matches WHERE long_matches.candidate = choices.candidate), 0) AS local_uses
                    FROM choices WHERE reading = ?1 AND uses >= 2 GROUP BY candidate
                    ORDER BY exact DESC, matching DESC, local_uses DESC, SUM(uses) DESC, candidate LIMIT 5
                    """, bindings: [request.reading, context3, context8]) { row in
                        let value = Database.text(row, at: 0)
                        let matchesLong = sqlite3_column_int(row, 1) > 0
                        // Latin names never use a short or empty context, and disappear
                        // from learning-based suggestions when their source is disabled.
                        if isLatinName(value) {
                            guard matchesLong, !context8.isEmpty, !context3.isEmpty,
                                  request.context.contains(where: { $0.isLetter || $0.isNumber }),
                                  isRegistered(request.reading, value) else { return }
                        }
                        if matchesLong {
                            exact.append(value)
                            exactUses.append(Int(sqlite3_column_int(row, 3)))
                        }
                        else if sqlite3_column_int(row, 2) > 0 { fallback.append(value) }
                        else { other.append(value) }
                    }
            } catch {
                return unlearned
            }
            // A confirmed, unambiguous long match outranks the model. Short
            // matches (including old histories) are used only without a long match.
            // Both conversion modes require a clear lead
            // in this context before overriding a conflicting model prediction.
            if hasLead(exactUses) {
                return Ranking(candidates: exact + [primary] + fallback + other, hasLearnedPreference: true)
            }
            if exact.isEmpty, fallback.count == 1 {
                return Ranking(candidates: [fallback[0], primary] + other, hasLearnedPreference: true)
            }
            return Ranking(candidates: [primary] + exact + fallback + other, hasLearnedPreference: false)
        }
    }

    struct HistoryEntry {
        let candidate: LearnedCandidate
        let day: Int64?
        let milliseconds: Int64?

        // The legacy day is a UTC bucket, not a known time of day.
        var sortTime: Int64? { milliseconds ?? day.map { $0 * 86_400_000 } }

        static func ordered(_ rows: [HistoryEntry], newestFirst: Bool) -> [HistoryEntry] {
            // Stable ties preserve the reading order. Unknown dates stay last in either direction.
            rows.sorted {
                switch ($0.sortTime, $1.sortTime) {
                case let (a?, b?): return newestFirst ? a > b : a < b
                case (_?, nil): return true
                default: return false
                }
            }
        }
    }

    static func historyEntries() throws -> [HistoryEntry] {
        try queue.sync {
            var entries: [HistoryEntry] = []
            try openDatabase().run("""
                SELECT reading, candidate, MAX(last_used_day),
                       MAX(CASE WHEN last_used_ms / 86400000 = last_used_day THEN last_used_ms END)
                FROM choices GROUP BY reading, candidate ORDER BY reading, candidate
                """) { row in
                    let candidate = LearnedCandidate(reading: Database.text(row, at: 0), text: Database.text(row, at: 1))
                    let day = sqlite3_column_type(row, 2) == SQLITE_NULL ? nil : sqlite3_column_int64(row, 2)
                    let time = sqlite3_column_type(row, 3) == SQLITE_NULL ? nil : sqlite3_column_int64(row, 3)
                    entries.append(HistoryEntry(candidate: candidate, day: day,
                                                milliseconds: time.flatMap { $0 / 86_400_000 == day ? $0 : nil }))
                }
            return entries
        }
    }

    static func entries() throws -> [LearnedCandidate] {
        try historyEntries().map(\.candidate)
    }

    static func forget(_ entries: [LearnedCandidate]) throws {
        guard !entries.isEmpty else { return }
        try queue.sync {
            let database = try openDatabase()
            try database.transaction {
                for entry in entries {
                    let binding = [entry.reading, entry.text]
                    try database.run("DELETE FROM choices WHERE reading = ? AND candidate = ?", bindings: binding)
                    try database.run("DELETE FROM preedit_choices WHERE reading = ? AND candidate = ?", bindings: binding)
                }
            }
            undo = nil
            publishLiveChoices(for: Set(entries.map(\.reading)))
            publishPreeditReadings()
        }
        notifyPreeditChange()
    }

    static var isEnabled: Bool {
        (try? LocalConversion.settingsSnapshot()["CandidateLearning"]) == "enabled"
    }

    private static func openDatabase() throws -> Database {
        if let database { return database }
        let directory = try LocalConversion.assetDirectory().appendingPathComponent("learning", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let opened = try Database(url: directory.appendingPathComponent("candidates.sqlite3"))
        database = opened
        return opened
    }

    // Keep exact counters and dates, including legacy NULLs and saturated use counts.
    private struct HistoryRow {
        enum Table: String {
            case short = "choices", long = "choice_contexts8", preedit = "preedit_choices"

            var predicate: String {
                switch self {
                case .short: return "reading = ? AND candidate = ? AND context = ?"
                case .long: return "reading = ? AND candidate = ? AND context3 = ? AND context8 = ?"
                case .preedit: return "keys = ? AND context = ? AND reading = ? AND candidate = ?"
                }
            }

            var columns: [String] {
                let dates = ["first_observed_day", "last_used_day"]
                let counts = self == .long ? ["uses"] : ["uses", "observed_uses"]
                return counts + dates + (self == .short ? ["last_used_ms"] : [])
            }
        }

        let table: Table
        let key: [String]
        let values: [Int64?]?

        init(_ table: Table, _ key: [String], in db: Database) throws {
            self.table = table
            self.key = key
            let columns = table.columns
            var prior: [Int64?]?
            try db.run("SELECT \(columns.joined(separator: ", ")) FROM \(table.rawValue) WHERE \(table.predicate)",
                       bindings: key) { row in
                prior = columns.indices.map {
                    sqlite3_column_type(row, Int32($0)) == SQLITE_NULL ? nil : sqlite3_column_int64(row, Int32($0))
                }
            }
            values = prior
        }

        func restore(in db: Database) throws {
            let target = "\(table.rawValue) WHERE \(table.predicate)"
            guard let values else {
                try db.run("DELETE FROM " + target, bindings: key)
                return
            }
            let assignments = zip(table.columns, values).map { column, value in
                column + " = " + (value.map(String.init) ?? "NULL")
            }
            try db.run("UPDATE \(table.rawValue) SET \(assignments.joined(separator: ", ")) WHERE \(table.predicate)",
                       bindings: key)
        }
    }

    private final class Database {
        func dataVersion() throws -> Int64 {
            var value: Int64?
            try run("PRAGMA data_version") { value = sqlite3_column_int64($0, 0) }
            guard let value else { throw ConversionError.unavailable }
            return value
        }

        private let handle: OpaquePointer
        let key: SymmetricKey

        init(url: URL) throws {
            var connection: OpaquePointer?
            let status = sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
            guard status == SQLITE_OK, let connection else {
                sqlite3_close(connection)
                throw ConversionError.unavailable
            }
            do {
                sqlite3_busy_timeout(connection, 150)
                try Self.run(connection, "PRAGMA secure_delete = ON")
                try Self.run(connection, "BEGIN IMMEDIATE")
                try Self.run(connection, """
                    CREATE TABLE IF NOT EXISTS choices (
                        reading TEXT NOT NULL, candidate TEXT NOT NULL, context TEXT NOT NULL, uses INTEGER NOT NULL,
                        PRIMARY KEY (reading, candidate, context)
                    ) WITHOUT ROWID
                    """)
                try Self.run(connection, "CREATE TABLE IF NOT EXISTS context_key (id INTEGER PRIMARY KEY, value BLOB NOT NULL)")
                try Self.run(connection, """
                    CREATE TABLE IF NOT EXISTS preedit_choices (
                        keys TEXT NOT NULL, context TEXT NOT NULL, reading TEXT NOT NULL, candidate TEXT NOT NULL,
                        uses INTEGER NOT NULL, PRIMARY KEY (keys, context, reading, candidate)
                    ) WITHOUT ROWID
                    """)
                try Self.addObservationColumns(connection, table: "choices",
                                               key: "reading = NEW.reading AND candidate = NEW.candidate AND context = NEW.context")
                try Self.addObservationColumns(connection, table: "preedit_choices",
                                               key: "keys = NEW.keys AND context = NEW.context AND reading = NEW.reading AND candidate = NEW.candidate")
                try Self.run(connection, """
                    CREATE TABLE IF NOT EXISTS choice_contexts8 (
                        reading TEXT NOT NULL, candidate TEXT NOT NULL, context3 TEXT NOT NULL, context8 TEXT NOT NULL,
                        uses INTEGER NOT NULL, first_observed_day INTEGER NOT NULL, last_used_day INTEGER NOT NULL,
                        PRIMARY KEY (reading, candidate, context3, context8)
                    ) WITHOUT ROWID
                    """)
                // Keep deletion compatible with earlier versions that only delete from choices.
                try Self.run(connection, """
                    CREATE TRIGGER IF NOT EXISTS choice_contexts8_delete AFTER DELETE ON choices BEGIN
                        DELETE FROM choice_contexts8 WHERE reading = OLD.reading AND candidate = OLD.candidate AND context3 = OLD.context;
                    END
                    """)
                try Self.run(connection, "INSERT OR IGNORE INTO context_key VALUES (1, randomblob(32))")
                var secret = Data()
                try Self.run(connection, "SELECT value FROM context_key WHERE id = 1") { row in
                    if let bytes = sqlite3_column_blob(row, 0) {
                        secret = Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 0)))
                    }
                }
                guard secret.count == 32 else { throw ConversionError.unavailable }
                try Self.run(connection, "COMMIT")
                handle = connection
                key = SymmetricKey(data: secret)
            } catch {
                try? Self.run(connection, "ROLLBACK")
                sqlite3_close(connection)
                throw error
            }
        }

        deinit { sqlite3_close(handle) }

        private static func addObservationColumns(_ connection: OpaquePointer, table: String, key: String) throws {
            var columns: Set<String> = []
            try run(connection, "PRAGMA table_info(\(table))") { row in _ = columns.insert(text(row, at: 1)) }
            for (name, type) in [("observed_uses", "INTEGER NOT NULL DEFAULT 0"),
                                 ("first_observed_day", "INTEGER"), ("last_used_day", "INTEGER")] where !columns.contains(name) {
                try run(connection, "ALTER TABLE \(table) ADD COLUMN \(name) \(type)")
            }
            if table == "choices", !columns.contains("last_used_ms") {
                try run(connection, "ALTER TABLE choices ADD COLUMN last_used_ms INTEGER")
            }
            // Older versions can change uses without recording a date. Mark its recency as unknown.
            try run(connection, """
                CREATE TRIGGER IF NOT EXISTS \(table)_legacy_update AFTER UPDATE OF uses ON \(table)
                WHEN NEW.observed_uses = OLD.observed_uses AND NEW.last_used_day IS NOT NULL BEGIN
                    UPDATE \(table) SET last_used_day = NULL WHERE \(key);
                END
                """)
        }

        func liveMatches(for readings: Set<String>?) throws -> [String: LiveMatches] {
            var result: [String: LiveMatches] = [:]
            func load(_ reading: String?) throws {
                let filter = reading == nil ? "" : "AND reading = ?"
                var previous: (reading: String, context: LiveContext, count: Int)?
                try run("""
                    SELECT reading, context3, context8, candidate, uses FROM choice_contexts8
                    WHERE uses >= 2 \(filter)
                    ORDER BY reading, context3, context8, uses DESC
                    """, bindings: reading.map { [$0] } ?? []) { row in
                    let raw = Self.text(row, at: 0)
                    let match = LiveContext(short: Self.text(row, at: 1), long: Self.text(row, at: 2))
                    let text = Self.text(row, at: 3)
                    let count = Int(sqlite3_column_int(row, 4))
                    if let last = previous, last.reading == raw, last.context == match {
                        if !CandidateHistory.hasLead([last.count, count]) { result[raw]?[match] = nil }
                        return
                    }
                    previous = (raw, match, count)
                    if !CandidateHistory.isLatinName(text) { result[raw, default: [:]][match] = text }
                }

                // Mirror rankedConversion when the previous line changes. Count
                // competing spellings before excluding registered Latin names.
                try run("""
                    SELECT reading, context, MIN(candidate) FROM choices
                    WHERE uses >= 2 \(filter)
                    GROUP BY reading, context HAVING COUNT(*) = 1
                    """, bindings: reading.map { [$0] } ?? []) { row in
                    let text = Self.text(row, at: 2)
                    guard !CandidateHistory.isLatinName(text) else { return }
                    let match = LiveContext(short: Self.text(row, at: 1), long: nil)
                    result[Self.text(row, at: 0), default: [:]][match] = text
                }
            }
            if let readings {
                for reading in readings { try load(reading) }
            } else {
                try load(nil)
            }
            return result
        }

        func preeditReadings() throws -> [String: [String: String]] {
            var winners: [String: [String: [String]]] = [:]
            try run("""
                SELECT keys, context, reading FROM (
                    SELECT keys, context, reading,
                           RANK() OVER (PARTITION BY keys, context ORDER BY SUM(uses) DESC) AS preference
                    FROM preedit_choices GROUP BY keys, context, reading HAVING SUM(uses) >= 2
                ) WHERE preference = 1
                """) { row in
                    winners[Self.text(row, at: 0), default: [:]][Self.text(row, at: 1), default: []].append(Self.text(row, at: 2))
                }
            return winners.mapValues { $0.compactMapValues { $0.count == 1 ? $0.first : nil } }.filter { !$0.value.isEmpty }
        }

        func transaction(_ changes: () throws -> Void) throws {
            try run("BEGIN IMMEDIATE")
            do {
                try changes()
                try run("COMMIT")
            } catch {
                try? run("ROLLBACK")
                throw error
            }
        }

        func contextKey(_ context: String) -> String {
            // The old IME only captured the current line. Preserve its HMACs.
            return CandidateHistory.contextKey3(context, using: key)
        }

        func contextKey8(_ context: String) -> String {
            // A line break is part of the long context, including at line start.
            return CandidateHistory.contextKey8(context, using: key)
        }

        func run(_ sql: String, bindings: [String] = [], row: (OpaquePointer) -> Void = { _ in }) throws {
            try Self.run(handle, sql, bindings: bindings, row: row)
        }

        static func text(_ statement: OpaquePointer, at column: Int32) -> String {
            guard let text = sqlite3_column_text(statement, column) else { return "" }
            return String(cString: text)
        }

        private static func run(_ connection: OpaquePointer, _ sql: String, bindings: [String] = [],
                                row: (OpaquePointer) -> Void = { _ in }) throws {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw ConversionError.unavailable
            }
            defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (index, value) in bindings.enumerated() {
                guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, transient) == SQLITE_OK else {
                    throw ConversionError.unavailable
                }
            }
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                row(statement)
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw ConversionError.unavailable }
        }
    }
}
