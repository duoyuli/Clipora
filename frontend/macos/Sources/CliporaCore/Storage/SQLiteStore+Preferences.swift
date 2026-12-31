import Foundation
import SQLite3

extension SQLiteStore {
    // MARK: Preferences

    public func loadPreferences() throws -> Preferences {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try loadPreferencesUnlocked()
    }

    private func rawPreferencesJSONUnlocked() throws -> String? {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT value FROM prefs WHERE key = 'preferences'")
        if try stmt.step(db: handle) { return stmt.columnText(0) }
        return nil
    }

    private static func decodePreferencesStored(_ json: String) -> Preferences {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Preferences.self, from: data) else {
            return Preferences()
        }
        return decoded
    }

    func loadPreferencesUnlocked() throws -> Preferences {
        guard let raw = try rawPreferencesJSONUnlocked() else { return Preferences() }
        return Self.decodePreferencesStored(raw)
    }

    public func savePreferences(_ prefs: Preferences) throws {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        try savePreferencesUnlocked(prefs)
    }

    func savePreferencesUnlocked(_ prefs: Preferences) throws {
        guard Preferences.isValidRetentionDays(prefs.retentionDays) else {
            throw StoreError.invalidRetentionDays(prefs.retentionDays)
        }
        guard Preferences.isValidDiskQuotaMB(prefs.diskQuotaMB) else {
            throw StoreError.invalidDiskQuotaMB(prefs.diskQuotaMB)
        }
        try writePreferencesJSONUnlocked(prefs)
    }

    func writePreferencesJSONUnlocked(_ prefs: Preferences) throws {
        let json = String(decoding: try JSONEncoder().encode(prefs), as: UTF8.self)
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "INSERT INTO prefs(key, value) VALUES('preferences', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value")
        stmt.bindText(1, json)
        _ = try stmt.step(db: handle)
    }

    @discardableResult
    public func updatePreferences(_ mutate: (inout Preferences) -> Void) throws -> Preferences {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        var prefs = try loadPreferencesUnlocked()
        mutate(&prefs)
        try savePreferencesUnlocked(prefs)
        return prefs
    }

    func setSelectedItemUnlocked(_ itemID: String) throws {
        var prefs = try loadPreferencesUnlocked()
        prefs.selectedItemID = itemID
        try savePreferencesUnlocked(prefs)
    }
}
