import Foundation
import SQLite3

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A prepared statement, finalized when it goes away.
final class SQLiteStatement {
    private var stmt: OpaquePointer?

    init(db: OpaquePointer, sql: String) throws {
        var prepared: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &prepared, nil)
        guard rc == SQLITE_OK, prepared != nil else {
            let message = String(cString: sqlite3_errmsg(db))
            if let prepared { sqlite3_finalize(prepared) }
            throw StoreError.database(L("准备 SQL 失败(\(rc)): \(message)", "SQL preparation failed (\(rc)): \(message)"))
        }
        stmt = prepared
    }

    deinit {
        if let stmt { sqlite3_finalize(stmt) }
    }

    func bindText(_ index: Int32, _ value: String?) {
        guard let stmt else { return }
        if let value {
            _ = value.withCString { sqlite3_bind_text(stmt, index, $0, -1, SQLITE_TRANSIENT_DESTRUCTOR) }
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    func bindInt(_ index: Int32, _ value: Int) {
        guard let stmt else { return }
        sqlite3_bind_int64(stmt, index, Int64(value))
    }

    func bindOptionalInt(_ index: Int32, _ value: Int?) {
        guard let stmt else { return }
        if let value { sqlite3_bind_int64(stmt, index, Int64(value)) } else { sqlite3_bind_null(stmt, index) }
    }

    func bindDouble(_ index: Int32, _ value: Double) {
        guard let stmt else { return }
        sqlite3_bind_double(stmt, index, value)
    }

    /// Returns true when a row is available, false when done.
    func step(db: OpaquePointer) throws -> Bool {
        guard let stmt else { return false }
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW { return true }
        if rc == SQLITE_DONE { return false }
        throw StoreError.database(L("SQLite 错误 \(rc): \(String(cString: sqlite3_errmsg(db)))", "SQLite error \(rc): \(String(cString: sqlite3_errmsg(db)))"))
    }

    func columnText(_ index: Int32) -> String {
        guard let stmt, let cString = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cString)
    }

    func columnOptionalText(_ index: Int32) -> String? {
        guard let stmt else { return nil }
        if sqlite3_column_type(stmt, index) == SQLITE_NULL { return nil }
        return columnText(index)
    }

    func columnInt(_ index: Int32) -> Int {
        guard let stmt else { return 0 }
        return Int(sqlite3_column_int64(stmt, index))
    }

    func columnInt64(_ index: Int32) -> Int64 {
        guard let stmt else { return 0 }
        return sqlite3_column_int64(stmt, index)
    }

    func columnDouble(_ index: Int32) -> Double {
        guard let stmt else { return 0 }
        return sqlite3_column_double(stmt, index)
    }

    func columnIsNull(_ index: Int32) -> Bool {
        guard let stmt else { return true }
        return sqlite3_column_type(stmt, index) == SQLITE_NULL
    }
}
