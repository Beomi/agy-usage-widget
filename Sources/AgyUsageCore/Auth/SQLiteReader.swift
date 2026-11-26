import Foundation
import SQLite3

/// Read-only SQLite helper for inspecting Antigravity IDE `state.vscdb` without mutating or locking it.
public enum SQLiteReader {
    public enum SQLiteError: LocalizedError, Sendable {
        case openFailed(String)
        case queryFailed(String)

        public var errorDescription: String? {
            switch self {
            case .openFailed(let message), .queryFailed(let message):
                return message
            }
        }
    }

    /// Reads `value` from `ItemTable` for the specified `key` using `SQLITE_OPEN_READONLY`.
    public static func readItemTableValue(databasePath: String, key: String) throws -> String? {
        guard FileManager.default.fileExists(atPath: databasePath) else {
            return nil
        }

        var db: OpaquePointer?
        let openCode = sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY, nil)
        guard openCode == SQLITE_OK, let db else {
            let errMsg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed (\(openCode))"
            if let db { sqlite3_close(db) }
            throw SQLiteError.openFailed(errMsg)
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 1000)

        let sql = "SELECT value FROM ItemTable WHERE key = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            let errMsg = String(cString: sqlite3_errmsg(db))
            throw SQLiteError.queryFailed(errMsg)
        }
        defer { sqlite3_finalize(stmt) }

        let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, key, -1, sqliteTransient)

        let stepCode = sqlite3_step(stmt)
        if stepCode == SQLITE_ROW {
            if let cString = sqlite3_column_text(stmt, 0) {
                return String(cString: cString)
            }
            if let blob = sqlite3_column_blob(stmt, 0) {
                let count = Int(sqlite3_column_bytes(stmt, 0))
                let data = Data(bytes: blob, count: count)
                return data.base64EncodedString()
            }
            return nil
        } else if stepCode == SQLITE_DONE {
            return nil
        } else {
            throw SQLiteError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
    }
}
