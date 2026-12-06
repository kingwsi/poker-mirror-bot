import Foundation
import SQLite3

/// Each insert is committed independently so an interrupted click remains visible.
struct History {
    let folder: URL

    @discardableResult
    func append(_ kind: String, state: State? = nil, move: String? = nil,
                chips: Int? = nil, attempt: String? = nil, button: String? = nil) throws -> Int64 {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var db: OpaquePointer?
        let path = folder.appendingPathComponent("history.sqlite").path
        let opened = sqlite3_open(path, &db)
        defer { sqlite3_close(db) }
        func failure() -> Failure { Failure("牌局数据库：" + String(cString: sqlite3_errmsg(db))) }
        guard opened == SQLITE_OK else { throw failure() }
        sqlite3_busy_timeout(db, 5000)
        let schema = """
        CREATE TABLE IF NOT EXISTS observations(
          id INTEGER PRIMARY KEY, time TEXT DEFAULT(strftime('%Y-%m-%dT%H:%M:%fZ','now')),
          kind TEXT NOT NULL, state TEXT, move TEXT, chips INTEGER, attempt TEXT, button TEXT)
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { throw failure() }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = "INSERT INTO observations(kind,state,move,chips,attempt,button) VALUES(?,?,?,?,?,?)"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
        let json = try state.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        for (index, value) in [kind, json, move, nil, attempt, button].enumerated() {
            if let value {
                guard sqlite3_bind_text(statement, Int32(index + 1), value, -1,
                                        unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
                else { throw failure() }
            }
        }
        if let chips { sqlite3_bind_int64(statement, 4, Int64(chips)) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
        return sqlite3_last_insert_rowid(db)
    }
}
