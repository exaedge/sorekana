import CryptoKit
import Foundation
import SQLite3

struct LearnedCandidate: Equatable {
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

    static func canLearn(_ request: ConversionRequest) -> Bool {
        request.localCandidates == nil && canLearn(request.reading)
    }

    static func canLearn(_ reading: String) -> Bool {
        (1...16).contains(reading.count) && reading.unicodeScalars.allSatisfy {
            (0x3041...0x3096).contains($0.value) || $0.value == 0x30FC
        }
    }

    static func candidate(_ text: String, for request: ConversionRequest, reading: String) -> LearnedCandidate? {
        guard request.localCandidates == nil, canLearn(reading), (1...24).contains(text.count), request.latin?.text != text,
              text.unicodeScalars.allSatisfy({ scalar in
                  switch scalar.value {
                  case 0x3005, 0x3007, 0x3041...0x3096, 0x30A1...0x30FA, 0x30FC, 0x3400...0x4DBF,
                       0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: return true
                  default: return false
                  }
              }) else { return nil }
        return LearnedCandidate(reading: reading, text: text)
    }

    static func record(_ choices: [CandidateSelection]) {
        guard !choices.isEmpty else { return }
        let day = String(Int(Date().timeIntervalSince1970 / 86_400))
        queue.async {
            guard isEnabled, let database = try? openDatabase() else { return }
            do {
                try database.transaction {
                    var seen: Set<[String]> = []
                    var seenLong: Set<[String]> = []
                    var seenPreedit: Set<[String]> = []
                    for choice in choices {
                        let reading = choice.candidate.reading
                        let text = choice.candidate.text
                        let key = [reading, text, database.contextKey(choice.context)]
                        if seen.insert(key).inserted {
                            try database.run("""
                                INSERT INTO choices (reading, candidate, context, uses, observed_uses, first_observed_day, last_used_day)
                                VALUES (?, ?, ?, 1, 1, ?4, ?4)
                                ON CONFLICT (reading, candidate, context) DO UPDATE SET
                                    uses = MIN(uses + 1, 10000), observed_uses = observed_uses + 1,
                                    first_observed_day = MIN(COALESCE(first_observed_day, excluded.first_observed_day), excluded.first_observed_day),
                                    last_used_day = MAX(COALESCE(last_used_day, excluded.last_used_day), excluded.last_used_day)
                                """, bindings: key + [day])
                        }
                        let longKey = key + [database.contextKey8(choice.context)]
                        if seenLong.insert(longKey).inserted {
                            try database.run("""
                                INSERT INTO choice_contexts8 (reading, candidate, context3, context8, uses, first_observed_day, last_used_day)
                                VALUES (?, ?, ?, ?, 1, ?5, ?5)
                                ON CONFLICT (reading, candidate, context3, context8) DO UPDATE SET
                                    uses = uses + 1,
                                    first_observed_day = MIN(first_observed_day, excluded.first_observed_day),
                                    last_used_day = MAX(last_used_day, excluded.last_used_day)
                                """, bindings: longKey + [day])
                        }
                        if let keys = choice.preeditKeys {
                            let binding = [keys, preeditContextKey(choice.context, using: database.key), reading, text]
                            guard seenPreedit.insert(binding).inserted else { continue }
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

    static func observePreeditChanges() {
        _ = DistributedNotificationCenter.default().addObserver(forName: preeditChanged, object: nil, queue: .main) { _ in
            preeditSnapshot = nil
            refreshPreeditReadings()
        }
        refreshPreeditReadings()
    }

    static func notifyPreeditChange() {
        DistributedNotificationCenter.default().postNotificationName(preeditChanged, object: nil, userInfo: nil,
                                                                      deliverImmediately: true)
    }

    static func refreshPreeditReadings() {
        queue.async { publishPreeditReadings() }
    }

    private static func publishPreeditReadings() {
        var snapshot: (SymmetricKey, [String: [String: String]])?
        if isEnabled, let database = try? openDatabase(), let readings = try? database.preeditReadings() {
            snapshot = (database.key, readings)
        }
        let updated = snapshot
        DispatchQueue.main.async { preeditSnapshot = updated }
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

    static func rankedConversion(for request: ConversionRequest, primary: String) -> Ranking {
        let unlearned = Ranking(candidates: [primary], hasLearnedPreference: false)
        guard canLearn(request) else { return unlearned }
        return queue.sync {
            guard isEnabled, let database = try? openDatabase() else { return unlearned }
            let context3 = database.contextKey(request.context)
            let context8 = database.contextKey8(request.context)
            var exact: [String] = []
            var fallback: [String] = []
            var other: [String] = []
            do {
                try database.run("""
                    WITH long_matches AS (
                        SELECT candidate FROM choice_contexts8
                        WHERE reading = ?1 AND context3 = ?2 AND context8 = ?3 AND uses >= 2
                    )
                    SELECT candidate, candidate IN (SELECT candidate FROM long_matches) AS exact,
                           MAX(CASE WHEN context = ?2 THEN 1 ELSE 0 END) AS matching
                    FROM choices WHERE reading = ?1 AND uses >= 2 GROUP BY candidate
                    ORDER BY exact DESC, matching DESC, SUM(uses) DESC, candidate LIMIT 5
                    """, bindings: [request.reading, context3, context8]) { row in
                        let value = Database.text(row, at: 0)
                        if sqlite3_column_int(row, 1) > 0 { exact.append(value) }
                        else if sqlite3_column_int(row, 2) > 0 { fallback.append(value) }
                        else { other.append(value) }
                    }
            } catch {
                return unlearned
            }
            // A confirmed, unambiguous long match outranks the model. Short
            // matches (including old histories) are used only without a long match.
            if exact.count == 1 {
                return Ranking(candidates: [exact[0], primary] + fallback + other, hasLearnedPreference: true)
            }
            if exact.isEmpty, fallback.count == 1 {
                return Ranking(candidates: [fallback[0], primary] + other, hasLearnedPreference: true)
            }
            return Ranking(candidates: [primary] + exact + fallback + other, hasLearnedPreference: false)
        }
    }

    static func entries() throws -> [LearnedCandidate] {
        try queue.sync {
            var entries: [LearnedCandidate] = []
            try openDatabase().run("""
                SELECT DISTINCT reading, candidate FROM choices ORDER BY reading, candidate
                """) { row in
                    entries.append(LearnedCandidate(reading: Database.text(row, at: 0), text: Database.text(row, at: 1)))
                }
            return entries
        }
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

    private final class Database {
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
            // Older versions can change uses without recording a date. Mark its recency as unknown.
            try run(connection, """
                CREATE TRIGGER IF NOT EXISTS \(table)_legacy_update AFTER UPDATE OF uses ON \(table)
                WHEN NEW.observed_uses = OLD.observed_uses AND NEW.last_used_day IS NOT NULL BEGIN
                    UPDATE \(table) SET last_used_day = NULL WHERE \(key);
                END
                """)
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
