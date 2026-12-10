import Foundation
import SQLite3

/// One protected database, with every query and key partitioned by the complete pinned scope.
final class ContinuityStore {
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Continuity")) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var resource = directory; var values = URLResourceValues(); values.isExcludedFromBackup = true
        try resource.setResourceValues(values)
        let path = directory.appending(path: "history.sqlite")
        var initialized = false
        defer { if !initialized { sqlite3_close(db); db = nil } }
        guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw storageError }
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: path.path)
        try execute("PRAGMA journal_mode=DELETE")
        try execute("PRAGMA synchronous=FULL")
        try execute("PRAGMA secure_delete=ON")
        try execute("PRAGMA temp_store=MEMORY")
        try execute("CREATE TABLE IF NOT EXISTS cursors(scope TEXT PRIMARY KEY, seq INTEGER NOT NULL DEFAULT 0, clear_seq INTEGER NOT NULL DEFAULT 0)")
        try execute("CREATE TABLE IF NOT EXISTS events(scope TEXT NOT NULL, id TEXT NOT NULL, seq INTEGER, kind TEXT NOT NULL, supersedes TEXT, data TEXT NOT NULL, PRIMARY KEY(scope,id))")
        try execute("CREATE INDEX IF NOT EXISTS event_order ON events(scope,seq)")
        try execute("CREATE TABLE IF NOT EXISTS forgotten(scope TEXT NOT NULL, id TEXT NOT NULL, PRIMARY KEY(scope,id))")
        try execute("CREATE TABLE IF NOT EXISTS outbox(scope TEXT NOT NULL, id TEXT NOT NULL, data TEXT NOT NULL, PRIMARY KEY(scope,id))")
        try execute("CREATE TABLE IF NOT EXISTS drafts(scope TEXT PRIMARY KEY,text TEXT NOT NULL)")
        try execute("CREATE VIRTUAL TABLE IF NOT EXISTS history_fts USING fts5(scope UNINDEXED, event_id UNINDEXED, text)")
        try execute("INSERT INTO history_fts(history_fts, rank) VALUES('secure-delete',1)")
        initialized = true
    }
    deinit { sqlite3_close(db) }
    private var storageError: APIError { .init(status: 0, code: "continuity_storage") }
    private func query(_ sql: String, _ values: [String] = []) throws -> [[String?]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw storageError }
        defer { sqlite3_finalize(statement) }
        for (index,value) in values.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index+1), value, -1, transient) == SQLITE_OK else { throw storageError }
        }
        var result: [[String?]] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return result }
            guard step == SQLITE_ROW else { throw storageError }
            result.append((0..<sqlite3_column_count(statement)).map { column in
                guard let bytes = sqlite3_column_text(statement,column) else { return nil }
                return String(cString: bytes)
            })
        }
    }
    private func execute(_ sql: String, _ values: [String] = []) throws { _ = try query(sql,values) }
    private func transaction(_ block: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do { try block(); try execute("COMMIT") }
        catch { try? execute("ROLLBACK"); throw error }
    }
    func cursor(_ scope: ContinuityScope) throws -> Int64 {
        Int64(try query("SELECT seq FROM cursors WHERE scope=?",[scope.key]).first.flatMap { $0[0] } ?? "0") ?? 0
    }
    func clearCursor(_ scope: ContinuityScope) throws -> Int64 {
        Int64(try query("SELECT clear_seq FROM cursors WHERE scope=?",[scope.key]).first.flatMap { $0[0] } ?? "0") ?? 0
    }
    func clearContext(_ scope: ContinuityScope) throws {
        try execute("INSERT INTO cursors(scope,clear_seq) VALUES(?,?) ON CONFLICT(scope) DO UPDATE SET clear_seq=excluded.clear_seq",[scope.key,String(try cursor(scope))])
    }
    private func encoded(_ event: ContinuityEvent) throws -> String { String(decoding: try JSONEncoder().encode(event), as: UTF8.self) }
    private func decoded(_ value: String) throws -> ContinuityEvent { try JSONDecoder().decode(ContinuityEvent.self,from: Data(value.utf8)) }
    private func isForgotten(_ id: UUID, scope: ContinuityScope) throws -> Bool {
        !(try query("SELECT id FROM forgotten WHERE scope=? AND id=?",[scope.key,id.uuidString])).isEmpty
    }
    private func redact(_ id: UUID, scope: ContinuityScope) throws {
        try execute("INSERT OR IGNORE INTO forgotten(scope,id) VALUES(?,?)",[scope.key,id.uuidString])
        try execute("DELETE FROM history_fts WHERE scope=? AND event_id=?",[scope.key,id.uuidString])
        if let data = try query("SELECT data FROM events WHERE scope=? AND id=?",[scope.key,id.uuidString]).first?.first, let data {
            let event = try decoded(data).tombstone()
            try execute("UPDATE events SET kind='forgotten',supersedes=NULL,data=? WHERE scope=? AND id=?",[try encoded(event),scope.key,id.uuidString])
        }
    }
    @discardableResult func apply(_ page: ContinuityPage, scope: ContinuityScope) throws -> Bool {
        guard page.events.count <= 100, !page.more || !page.events.isEmpty else { throw APIError(status: 0,code:"invalid_feed") }
        var newlyForgotten = false
        try transaction {
            var cursor = try cursor(scope)
            var previous: Int64 = -1
            for row in page.events {
                let event = row.event
                guard event.conversation_id == scope.conversation, row.seq > 0, row.seq > previous,
                      (event.text?.utf8.count ?? 0) <= 48000 else { throw APIError(status:403,code:"invalid_feed") }
                previous = row.seq
                guard row.seq > cursor else { continue }
                if event.kind == "forget", let target = event.target {
                    if try !isForgotten(target,scope:scope) { newlyForgotten = true }
                    try redact(target,scope:scope)
                }
                if event.kind == "forgotten" {
                    if try !isForgotten(event.id,scope:scope) { newlyForgotten = true }
                    try redact(event.id,scope:scope)
                }
                let saved = try isForgotten(event.id,scope:scope) ? event.tombstone() : event
                if let old = try query("SELECT data FROM events WHERE scope=? AND id=?",[scope.key,event.id.uuidString]).first?.first, let old,
                   try decoded(old) != saved, saved.kind != "forgotten" { throw APIError(status:409,code:"event_conflict") }
                try execute("INSERT INTO events(scope,id,seq,kind,supersedes,data) VALUES(?,?,?,?,?,?) ON CONFLICT(scope,id) DO UPDATE SET seq=excluded.seq,kind=excluded.kind,supersedes=excluded.supersedes,data=excluded.data",
                    [scope.key,event.id.uuidString,String(row.seq),saved.kind,saved.supersedes?.uuidString ?? "",try encoded(saved)])
                try execute("DELETE FROM history_fts WHERE scope=? AND event_id=?",[scope.key,event.id.uuidString])
                if ["user","assistant"].contains(saved.kind), let text = saved.text {
                    try execute("INSERT INTO history_fts(scope,event_id,text) VALUES(?,?,?)",[scope.key,event.id.uuidString,text])
                }
                cursor = row.seq
            }
            try execute("INSERT INTO cursors(scope,seq) VALUES(?,?) ON CONFLICT(scope) DO UPDATE SET seq=excluded.seq",[scope.key,String(cursor)])
        }
        return newlyForgotten
    }
    func rows(_ scope: ContinuityScope, limit: Int = 500) throws -> [ContinuityRow] {
        let rows = try query("SELECT seq,data FROM events WHERE scope=? AND kind IN ('user','assistant') ORDER BY seq DESC LIMIT ?",[scope.key,String(limit)])
        let decoded = try rows.compactMap { row -> ContinuityRow? in
            guard let seq = row[0].flatMap(Int64.init), let data = row[1] else { return nil }
            return .init(seq:seq,event:try self.decoded(data))
        }.reversed()
        // Only assistant revisions collapse; user amendments remain in chronological history.
        var superseded: Set<UUID> = []
        for row in decoded where row.event.kind == "assistant" {
            guard let turn = row.event.turn_id, !turn.isEmpty else { continue }
            var prior = row.event.supersedes; var seen: Set<UUID> = []
            while let id = prior, seen.insert(id).inserted, let old = try event(id,scope:scope), old.kind == "assistant", old.turn_id == turn {
                superseded.insert(id); prior = old.supersedes
            }
        }
        return decoded.filter { !superseded.contains($0.id) }
    }
    func event(_ id: UUID, scope: ContinuityScope) throws -> ContinuityEvent? {
        guard let data = try query("SELECT data FROM events WHERE scope=? AND id=? AND kind IN ('user','assistant')",[scope.key,id.uuidString]).first?.first, let data else { return nil }
        return try decoded(data)
    }
    func search(_ text: String, scope: ContinuityScope) throws -> [ContinuityEvent] {
        let text = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 500 else { return [] }
        let tokens = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let ftsQuery = tokens.isEmpty
            ? "\"" + text.replacingOccurrences(of:"\"",with:"\"\"") + "\""
            : tokens.map { "\"" + $0.replacingOccurrences(of:"\"",with:"\"\"") + "\"*" }.joined(separator:" AND ")
        let matches = try query("SELECT event_id FROM history_fts WHERE history_fts MATCH ? AND scope=? LIMIT 100",[ftsQuery,scope.key])
        var result: [ContinuityEvent] = []; var found: Set<UUID> = []
        for match in matches {
            guard let raw = match.first ?? nil, let id = UUID(uuidString:raw), var item = try event(id,scope:scope) else { continue }
            var seen: Set<UUID> = [id]
            while let next = try query("SELECT data FROM events WHERE scope=? AND supersedes=? AND kind IN ('user','assistant') ORDER BY seq DESC LIMIT 1",[scope.key,item.id.uuidString]).first?.first, let next {
                let amendment = try decoded(next)
                guard seen.insert(amendment.id).inserted else { break }
                if amendment.kind == "assistant", amendment.turn_id == nil || amendment.turn_id != item.turn_id || item.kind != "assistant" { break }
                item = amendment
            }
            if found.insert(item.id).inserted { result.append(item) }
        }
        return result
    }
    func forget(_ event: ContinuityEvent, scope: ContinuityScope, device: UUID, now: Date = Date()) throws {
        guard event.conversation_id == scope.conversation else { throw APIError(status:403,code:"company_mismatch") }
        let tombstone = ContinuityEvent(event_id:UUID(),conversation_id:scope.conversation,device_id:device,topic_id:"",kind:"forget",created_at:Int64(now.timeIntervalSince1970),text:"",target:event.id)
        try transaction {
            try redact(event.id,scope:scope)
            try execute("INSERT INTO outbox(scope,id,data) VALUES(?,?,?)",[scope.key,tombstone.id.uuidString,try encoded(tombstone)])
        }
    }
    func pending(_ scope: ContinuityScope) throws -> [(UUID,Data)] {
        try query("SELECT id,data FROM outbox WHERE scope=? ORDER BY rowid",[scope.key]).compactMap { row in
            guard let raw = row[0], let id = UUID(uuidString:raw), let text = row[1] else { return nil }
            return (id,Data(text.utf8))
        }
    }
    func acknowledge(_ id: UUID, scope: ContinuityScope) throws { try execute("DELETE FROM outbox WHERE scope=? AND id=?",[scope.key,id.uuidString]) }
    func pendingCount(_ scope: ContinuityScope) throws -> Int {
        Int(try query("SELECT COUNT(*) FROM outbox WHERE scope=?",[scope.key]).first.flatMap { $0[0] } ?? "0") ?? 0
    }
    func draft(_ scope: ContinuityScope) throws -> String { try query("SELECT text FROM drafts WHERE scope=?",[scope.key]).first.flatMap { $0[0] } ?? "" }
    func saveDraft(_ text: String, scope: ContinuityScope) throws {
        try execute("INSERT INTO drafts(scope,text) VALUES(?,?) ON CONFLICT(scope) DO UPDATE SET text=excluded.text",[scope.key,text])
    }
}
