import Foundation
import SQLite3

/// Read-only, mtime-cached lookup for Orca tab titles (`conversationName`) stored in
/// `~/Library/Application Support/orca/agent-session-domain.db`.
final class OrcaSessionTitleIndex {
    private struct CacheStamp: Equatable {
        let dbPath: String
        let dbModified: Date?
        let dbSize: Int?
        let walModified: Date?
        let walSize: Int?
    }

    private let home: URL
    private var lastStamps: [CacheStamp] = []
    private var codexTitles: [String: String] = [:]
    private var antigravityTitles: [String: String] = [:]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home.standardizedFileURL
    }

    func refresh() {
        let candidates = candidateDBURLs()
        let stamps = candidates.map(stamp(for:))
        guard stamps != lastStamps else { return }
        lastStamps = stamps

        var nextCodex: [String: String] = [:]
        var nextAntigravity: [String: String] = [:]
        for url in candidates {
            loadTitles(from: url, codex: &nextCodex, antigravity: &nextAntigravity)
        }
        codexTitles = nextCodex
        antigravityTitles = nextAntigravity
    }

    func codexTitle(for threadID: String) -> String? {
        codexTitles[threadID]
    }

    func antigravityTitle(for conversationID: String) -> String? {
        antigravityTitles[conversationID]
    }

    private func candidateDBURLs() -> [URL] {
        let fm = FileManager.default
        let raw = [
            home.appendingPathComponent("Library/Application Support/orca/agent-session-domain.db"),
            home.appendingPathComponent("Library/Application Support/Orca/agent-session-domain.db"),
            home.appendingPathComponent(".local/share/orca/agent-session-domain.db")
        ]
        var seen = Set<AnyHashable>()
        var result: [URL] = []
        for url in raw {
            let std = url.standardizedFileURL
            guard fm.fileExists(atPath: std.path) else { continue }
            let key: AnyHashable
            if let id = try? std.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? AnyHashable {
                key = id
            } else {
                key = std.resolvingSymlinksInPath().path.lowercased()
            }
            if seen.insert(key).inserted {
                result.append(std)
            }
        }
        return result
    }

    private func stamp(for dbURL: URL) -> CacheStamp {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let dbVals = try? dbURL.resourceValues(forKeys: keys)
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        let walVals = try? walURL.resourceValues(forKeys: keys)
        return CacheStamp(
            dbPath: dbURL.path,
            dbModified: dbVals?.contentModificationDate,
            dbSize: dbVals?.fileSize,
            walModified: walVals?.contentModificationDate,
            walSize: walVals?.fileSize
        )
    }

    private func loadTitles(from dbURL: URL, codex: inout [String: String], antigravity: inout [String: String]) {
        let fm = FileManager.default
        let hasWAL = fm.fileExists(atPath: dbURL.path + "-wal")
        let hasSHM = fm.fileExists(atPath: dbURL.path + "-shm")
        let hasJournal = fm.fileExists(atPath: dbURL.path + "-journal")
        let useMutableRO = (hasWAL && hasSHM) || hasJournal
        let primaryURI = dbURL.absoluteString + (useMutableRO ? "?mode=ro" : "?mode=ro&immutable=1")

        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        var openRC = sqlite3_open_v2(primaryURI, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        if openRC != SQLITE_OK && useMutableRO {
            if db != nil {
                sqlite3_close(db)
                db = nil
            }
            openRC = sqlite3_open_v2(dbURL.absoluteString + "?mode=ro&immutable=1", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        }
        guard openRC == SQLITE_OK else { return }
        sqlite3_busy_timeout(db, 80)

        let query = "SELECT record_json FROM agent_session_records"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return }

        while sqlite3_step(statement) == SQLITE_ROW {
            guard let ptr = sqlite3_column_text(statement, 0) else { continue }
            let raw = String(cString: ptr)
            guard let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawName = obj["conversationName"] as? String else { continue }
            let cleanName = rawName.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !cleanName.isEmpty else { continue }
            let title = String(cleanName.prefix(72))

            guard let chain = obj["providerHandleChain"] as? [[String: Any]] else { continue }
            for entry in chain {
                guard let handle = entry["handle"] as? [String: Any] else { continue }
                if let threadID = handle["threadId"] as? String, !threadID.isEmpty {
                    codex[threadID] = title
                }
                if let nativeID = handle["nativeId"] as? String, !nativeID.isEmpty {
                    antigravity[nativeID] = title
                }
            }
        }
    }
}
