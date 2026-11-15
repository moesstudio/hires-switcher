import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum DatabaseError: Error, LocalizedError {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite open failed: \(msg)"
        case .prepareFailed(let msg): return "SQLite prepare failed: \(msg)"
        case .stepFailed(let msg): return "SQLite step failed: \(msg)"
        }
    }
}

/// Owns the underlying SQLite C pointer so deinit can safely close it without actor-isolation friction.
private final class SQLiteHandle: @unchecked Sendable {
    var pointer: OpaquePointer?

    init(_ pointer: OpaquePointer) {
        self.pointer = pointer
    }

    func close() {
        if let pointer {
            sqlite3_close(pointer)
            self.pointer = nil
        }
    }

    deinit {
        close()
    }
}

/// Single-writer actor managing all local SQLite 3 persistence with parameterized queries.
public actor DatabaseStore {
    private let handle: SQLiteHandle
    private var db: OpaquePointer? { handle.pointer }
    private let ownerAccount: String

    /// Opens or creates a SQLite database at `path` (supports `:memory:` for tests).
    public init(path: String, ownerAccount: String = "local") throws {
        self.ownerAccount = ownerAccount

        if path != ":memory:" {
            let dir = URL(fileURLWithPath: path).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &connection, flags, nil) == SQLITE_OK, let connection else {
            let msg = connection.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let connection { sqlite3_close(connection) }
            throw DatabaseError.openFailed(msg)
        }
        self.handle = SQLiteHandle(connection)

        if path != ":memory:" {
            try Self.exec(connection, sql: "pragma journal_mode = wal;")
        }
        for statement in SchemaSQL.statements {
            try Self.exec(connection, sql: statement)
        }
        try Self.migratePreferencesColumnsIfNeeded(connection)
    }

    /// Default application support path for production persistence.
    public static func defaultDatabasePath() -> String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("HiResSwitcher", isDirectory: true)
            .appendingPathComponent("hires_switcher.sqlite")
            .path
    }

    /// Explicitly closes the SQLite connection (used during clean app shutdown).
    public func close() {
        handle.close()
    }

    // MARK: - Preferences

    /// Loads the active `AppPreferences` row for `ownerAccount`, creating defaults if missing.
    public func loadPreferences() throws -> AppPreferences {
        let sql = """
        select p.id, p.owner_account, p.menubar_display_mode, p.bit_depth_switching_enabled,
               p.prefer_sample_rate_multiples, p.launch_at_login, d.device_uid,
               p.selected_script_path, p.script_timeout_ms, p.auto_switch_paused,
               p.max_sample_rate_hz, p.multi_player_detection_enabled
        from app_preferences p
        left join audio_devices d on d.id = p.selected_device_id
        where p.owner_account = ? and p.is_active = 1
        limit 1;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: ownerAccount)

        if sqlite3_step(stmt) == SQLITE_ROW {
            let mode = columnText(stmt, index: 2) ?? "icon"
            return AppPreferences(
                id: columnText(stmt, index: 0) ?? UUID().uuidString,
                ownerAccount: columnText(stmt, index: 1) ?? ownerAccount,
                showSampleRateInMenuBar: mode != "icon",
                bitDepthSwitchingEnabled: sqlite3_column_int(stmt, 3) == 1,
                preferSampleRateMultiples: sqlite3_column_int(stmt, 4) == 1,
                launchAtLogin: sqlite3_column_int(stmt, 5) == 1,
                selectedDeviceUID: columnText(stmt, index: 6),
                selectedScriptPath: columnText(stmt, index: 7),
                scriptTimeoutMs: Int(sqlite3_column_int(stmt, 8)),
                autoSwitchPaused: sqlite3_column_int(stmt, 9) == 1,
                maxSampleRateHz: columnInt(stmt, index: 10),
                multiPlayerDetectionEnabled: sqlite3_column_int(stmt, 11) == 1
            )
        }

        let defaults = AppPreferences(ownerAccount: ownerAccount)
        try savePreferences(defaults)
        return defaults
    }

    /// Upserts the single active `AppPreferences` row for `ownerAccount`.
    public func savePreferences(_ prefs: AppPreferences) throws {
        let now = AudioFormatting.iso8601UTC()
        let selectedDeviceRowID = try prefs.selectedDeviceUID.flatMap { try deviceRowID(forUID: $0) }

        let existsSQL = "select id from app_preferences where owner_account = ? and is_active = 1 limit 1;"
        let checkStmt = try prepare(existsSQL)
        defer { sqlite3_finalize(checkStmt) }
        bindText(checkStmt, index: 1, value: ownerAccount)

        if sqlite3_step(checkStmt) == SQLITE_ROW, let existingID = columnText(checkStmt, index: 0) {
            let updateSQL = """
            update app_preferences
            set menubar_display_mode = ?, bit_depth_switching_enabled = ?,
                prefer_sample_rate_multiples = ?, launch_at_login = ?,
                selected_device_id = ?, selected_script_path = ?,
                script_timeout_ms = ?, auto_switch_paused = ?,
                max_sample_rate_hz = ?, multi_player_detection_enabled = ?,
                updated_at = ?
            where id = ? and owner_account = ?;
            """
            let stmt = try prepare(updateSQL)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: prefs.effectiveDisplayMode.rawValue)
            sqlite3_bind_int(stmt, 2, prefs.bitDepthSwitchingEnabled ? 1 : 0)
            sqlite3_bind_int(stmt, 3, prefs.preferSampleRateMultiples ? 1 : 0)
            sqlite3_bind_int(stmt, 4, prefs.launchAtLogin ? 1 : 0)
            bindOptionalText(stmt, index: 5, value: selectedDeviceRowID)
            bindOptionalText(stmt, index: 6, value: prefs.selectedScriptPath)
            sqlite3_bind_int(stmt, 7, Int32(prefs.scriptTimeoutMs))
            sqlite3_bind_int(stmt, 8, prefs.autoSwitchPaused ? 1 : 0)
            bindOptionalInt(stmt, index: 9, value: prefs.maxSampleRateHz)
            sqlite3_bind_int(stmt, 10, prefs.multiPlayerDetectionEnabled ? 1 : 0)
            bindText(stmt, index: 11, value: now)
            bindText(stmt, index: 12, value: existingID)
            bindText(stmt, index: 13, value: ownerAccount)
            try stepDone(stmt)
        } else {
            let insertSQL = """
            insert into app_preferences (
                id, owner_account, is_active, menubar_display_mode, bit_depth_switching_enabled,
                prefer_sample_rate_multiples, launch_at_login, selected_device_id,
                selected_script_path, script_timeout_ms, auto_switch_paused,
                max_sample_rate_hz, multi_player_detection_enabled, created_at, updated_at
            ) values (?, ?, 1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            let stmt = try prepare(insertSQL)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: prefs.id)
            bindText(stmt, index: 2, value: ownerAccount)
            bindText(stmt, index: 3, value: prefs.effectiveDisplayMode.rawValue)
            sqlite3_bind_int(stmt, 4, prefs.bitDepthSwitchingEnabled ? 1 : 0)
            sqlite3_bind_int(stmt, 5, prefs.preferSampleRateMultiples ? 1 : 0)
            sqlite3_bind_int(stmt, 6, prefs.launchAtLogin ? 1 : 0)
            bindOptionalText(stmt, index: 7, value: selectedDeviceRowID)
            bindOptionalText(stmt, index: 8, value: prefs.selectedScriptPath)
            sqlite3_bind_int(stmt, 9, Int32(prefs.scriptTimeoutMs))
            sqlite3_bind_int(stmt, 10, prefs.autoSwitchPaused ? 1 : 0)
            bindOptionalInt(stmt, index: 11, value: prefs.maxSampleRateHz)
            sqlite3_bind_int(stmt, 12, prefs.multiPlayerDetectionEnabled ? 1 : 0)
            bindText(stmt, index: 13, value: now)
            bindText(stmt, index: 14, value: now)
            try stepDone(stmt)
        }
    }

    // MARK: - Audio Devices & Supported Formats

    /// Synchronizes current CoreAudio devices into SQLite, marking absent devices disconnected.
    public func syncDevices(_ devices: [AudioOutputDevice]) throws {
        let now = AudioFormatting.iso8601UTC()
        try withTransaction {
            let markDisconnected = "update audio_devices set is_connected = 0, is_system_default = 0, updated_at = ? where owner_account = ?;"
            let resetStmt = try prepare(markDisconnected)
            defer { sqlite3_finalize(resetStmt) }
            bindText(resetStmt, index: 1, value: now)
            bindText(resetStmt, index: 2, value: ownerAccount)
            try stepDone(resetStmt)

            for device in devices {
                let rowID = try upsertDevice(device, now: now)
                try replaceSupportedFormats(device.supportedFormats, forDeviceRowID: rowID, now: now)
            }
        }
    }

    /// Loads known devices scoped to `ownerAccount`.
    public func listDevices(connectedOnly: Bool = false) throws -> [AudioOutputDevice] {
        let sql = """
        select id, device_uid, coreaudio_id, name, transport_type,
               is_system_default, is_connected, current_sample_rate_hz, current_bit_depth
        from audio_devices
        where owner_account = ? \(connectedOnly ? "and is_connected = 1" : "")
        order by is_system_default desc, name asc;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: ownerAccount)

        var results: [AudioOutputDevice] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let rowID = columnText(stmt, index: 0) ?? ""
            let uid = columnText(stmt, index: 1) ?? ""
            let coreAudioID = UInt32(max(0, sqlite3_column_int64(stmt, 2)))
            let name = columnText(stmt, index: 3) ?? "Audio Device"
            let transportRaw = columnText(stmt, index: 4) ?? "unknown"
            let isDefault = sqlite3_column_int(stmt, 5) == 1
            let isConnected = sqlite3_column_int(stmt, 6) == 1
            let currentRate = Int(sqlite3_column_int(stmt, 7))
            let currentDepth: Int? = sqlite3_column_type(stmt, 8) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, 8))
            let formats = try loadSupportedFormats(deviceRowID: rowID)

            results.append(
                AudioOutputDevice(
                    id: rowID,
                    deviceUID: uid,
                    coreAudioID: coreAudioID,
                    name: name,
                    transportType: AudioTransportType(rawValue: transportRaw) ?? .unknown,
                    isSystemDefault: isDefault,
                    isConnected: isConnected,
                    currentSampleRateHz: currentRate,
                    currentBitDepth: currentDepth,
                    supportedFormats: formats
                )
            )
        }
        return results
    }

    // MARK: - Tracks & Switch Events

    /// Inserts a detected track format snapshot and returns its primary key ID.
    @discardableResult
    public func recordDetectedTrack(_ track: TrackAudioFormat) throws -> String {
        let id = UUID().uuidString
        let now = AudioFormatting.iso8601UTC()
        let detected = AudioFormatting.iso8601UTC(track.detectedAt)
        let sql = """
        insert into detected_tracks (
            id, owner_account, source_app, track_fingerprint, sample_rate_hz,
            bit_depth, detection_method, detected_at, created_at, updated_at
        ) values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        bindText(stmt, index: 2, value: ownerAccount)
        bindText(stmt, index: 3, value: track.sourceApp)
        bindText(stmt, index: 4, value: track.trackFingerprint)
        sqlite3_bind_int(stmt, 5, Int32(track.sampleRateHz))
        bindOptionalInt(stmt, index: 6, value: track.bitDepth)
        bindText(stmt, index: 7, value: track.detectionMethod.rawValue)
        bindText(stmt, index: 8, value: detected)
        bindText(stmt, index: 9, value: now)
        bindText(stmt, index: 10, value: now)
        try stepDone(stmt)
        return id
    }

    /// Inserts a CoreAudio switch audit event.
    public func recordSwitchEvent(_ event: SwitchEventRecord) throws {
        guard let deviceRowID = try deviceRowID(forUID: event.deviceUID) else { return }
        let now = AudioFormatting.iso8601UTC(event.createdAt)
        let sql = """
        insert into switch_events (
            id, owner_account, track_id, device_id, previous_rate_hz, requested_rate_hz,
            applied_rate_hz, requested_bit_depth, applied_bit_depth, resolution_strategy,
            status, error_code, script_invoked, script_exit_code, duration_ms, created_at, updated_at
        ) values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: event.id)
        bindText(stmt, index: 2, value: ownerAccount)
        bindOptionalText(stmt, index: 3, value: event.trackID)
        bindText(stmt, index: 4, value: deviceRowID)
        sqlite3_bind_int(stmt, 5, Int32(event.previousRateHz))
        sqlite3_bind_int(stmt, 6, Int32(event.requestedRateHz))
        sqlite3_bind_int(stmt, 7, Int32(event.appliedRateHz))
        bindOptionalInt(stmt, index: 8, value: event.requestedBitDepth)
        bindOptionalInt(stmt, index: 9, value: event.appliedBitDepth)
        bindText(stmt, index: 10, value: event.strategy.rawValue)
        bindText(stmt, index: 11, value: event.status.rawValue)
        bindOptionalText(stmt, index: 12, value: event.errorCode)
        sqlite3_bind_int(stmt, 13, event.scriptInvoked ? 1 : 0)
        bindOptionalInt(stmt, index: 14, value: event.scriptExitCode.map(Int.init))
        sqlite3_bind_int(stmt, 15, Int32(event.durationMs))
        bindText(stmt, index: 16, value: now)
        bindText(stmt, index: 17, value: now)
        try stepDone(stmt)
    }

    /// Returns count of stored switch events for `ownerAccount`.
    public func switchEventCount() throws -> Int {
        let sql = "select count(*) from switch_events where owner_account = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: ownerAccount)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(stmt, 0))
    }

    /// Returns the most recent switch events joined with track/device metadata for UI display.
    public func recentSwitchEvents(limit: Int = 12) throws -> [SwitchHistoryItem] {
        let clampedLimit = max(1, min(100, limit))
        let sql = """
        select se.id, se.created_at, coalesce(t.source_app, 'Audio Stream'),
               coalesce(t.track_fingerprint, 'System Stream'),
               coalesce(d.name, 'Output Device'),
               se.previous_rate_hz, se.requested_rate_hz, se.applied_rate_hz,
               se.applied_bit_depth, se.resolution_strategy, se.status, se.duration_ms
        from switch_events se
        left join detected_tracks t on t.id = se.track_id
        left join audio_devices d on d.id = se.device_id
        where se.owner_account = ?
        order by se.created_at desc, se.rowid desc
        limit ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: ownerAccount)
        sqlite3_bind_int(stmt, 2, Int32(clampedLimit))

        var items: [SwitchHistoryItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let strategyRaw = columnText(stmt, index: 9) ?? ResolutionStrategy.exact.rawValue
            let statusRaw = columnText(stmt, index: 10) ?? SwitchStatus.applied.rawValue
            items.append(
                SwitchHistoryItem(
                    id: columnText(stmt, index: 0) ?? UUID().uuidString,
                    createdAt: columnText(stmt, index: 1) ?? "",
                    sourceApp: columnText(stmt, index: 2) ?? "Audio Stream",
                    trackTitle: columnText(stmt, index: 3) ?? "System Stream",
                    deviceName: columnText(stmt, index: 4) ?? "Output Device",
                    previousRateHz: Int(sqlite3_column_int(stmt, 5)),
                    requestedRateHz: Int(sqlite3_column_int(stmt, 6)),
                    appliedRateHz: Int(sqlite3_column_int(stmt, 7)),
                    appliedBitDepth: columnInt(stmt, index: 8),
                    strategy: ResolutionStrategy(rawValue: strategyRaw) ?? .exact,
                    status: SwitchStatus(rawValue: statusRaw) ?? .applied,
                    durationMs: Int(sqlite3_column_int(stmt, 11))
                )
            )
        }
        return items
    }

    /// Keeps only the latest `keepLatest` rows in `switch_events` and `detected_tracks`.
    public func pruneHistory(keepLatest: Int = 1000) throws {
        let limit = max(1, keepLatest)
        try withTransaction {
            let pruneSwitches = """
            delete from switch_events
            where owner_account = ?
              and id not in (
                select id from switch_events where owner_account = ?
                order by created_at desc limit ?
              );
            """
            let sStmt = try prepare(pruneSwitches)
            defer { sqlite3_finalize(sStmt) }
            bindText(sStmt, index: 1, value: ownerAccount)
            bindText(sStmt, index: 2, value: ownerAccount)
            sqlite3_bind_int(sStmt, 3, Int32(limit))
            try stepDone(sStmt)

            let pruneTracks = """
            delete from detected_tracks
            where owner_account = ?
              and id not in (
                select id from detected_tracks where owner_account = ?
                order by detected_at desc limit ?
              );
            """
            let tStmt = try prepare(pruneTracks)
            defer { sqlite3_finalize(tStmt) }
            bindText(tStmt, index: 1, value: ownerAccount)
            bindText(tStmt, index: 2, value: ownerAccount)
            sqlite3_bind_int(tStmt, 3, Int32(limit))
            try stepDone(tStmt)
        }
    }

    // MARK: - Private Helpers

    private func upsertDevice(_ device: AudioOutputDevice, now: String) throws -> String {
        if let existingRowID = try deviceRowID(forUID: device.deviceUID) {
            let updateSQL = """
            update audio_devices
            set coreaudio_id = ?, name = ?, transport_type = ?, is_system_default = ?,
                is_connected = ?, max_supported_rate_hz = ?, current_sample_rate_hz = ?,
                current_bit_depth = ?, last_seen_at = ?, updated_at = ?
            where id = ? and owner_account = ?;
            """
            let stmt = try prepare(updateSQL)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, sqlite3_int64(device.coreAudioID))
            bindText(stmt, index: 2, value: device.name)
            bindText(stmt, index: 3, value: device.transportType.rawValue)
            sqlite3_bind_int(stmt, 4, device.isSystemDefault ? 1 : 0)
            sqlite3_bind_int(stmt, 5, device.isConnected ? 1 : 0)
            sqlite3_bind_int(stmt, 6, Int32(max(1, device.maxSupportedRateHz)))
            sqlite3_bind_int(stmt, 7, Int32(max(1, device.currentSampleRateHz)))
            bindOptionalInt(stmt, index: 8, value: device.currentBitDepth)
            bindText(stmt, index: 9, value: now)
            bindText(stmt, index: 10, value: now)
            bindText(stmt, index: 11, value: existingRowID)
            bindText(stmt, index: 12, value: ownerAccount)
            try stepDone(stmt)
            return existingRowID
        }

        let newID = UUID().uuidString
        let insertSQL = """
        insert into audio_devices (
            id, owner_account, device_uid, coreaudio_id, name, transport_type,
            is_system_default, is_connected, max_supported_rate_hz,
            current_sample_rate_hz, current_bit_depth, last_seen_at, created_at, updated_at
        ) values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        let stmt = try prepare(insertSQL)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: newID)
        bindText(stmt, index: 2, value: ownerAccount)
        bindText(stmt, index: 3, value: device.deviceUID)
        sqlite3_bind_int64(stmt, 4, sqlite3_int64(device.coreAudioID))
        bindText(stmt, index: 5, value: device.name)
        bindText(stmt, index: 6, value: device.transportType.rawValue)
        sqlite3_bind_int(stmt, 7, device.isSystemDefault ? 1 : 0)
        sqlite3_bind_int(stmt, 8, device.isConnected ? 1 : 0)
        sqlite3_bind_int(stmt, 9, Int32(max(1, device.maxSupportedRateHz)))
        sqlite3_bind_int(stmt, 10, Int32(max(1, device.currentSampleRateHz)))
        bindOptionalInt(stmt, index: 11, value: device.currentBitDepth)
        bindText(stmt, index: 12, value: now)
        bindText(stmt, index: 13, value: now)
        bindText(stmt, index: 14, value: now)
        try stepDone(stmt)
        return newID
    }

    private func replaceSupportedFormats(_ formats: [SupportedAudioFormat], forDeviceRowID deviceRowID: String, now: String) throws {
        let delStmt = try prepare("delete from device_supported_formats where device_id = ?;")
        defer { sqlite3_finalize(delStmt) }
        bindText(delStmt, index: 1, value: deviceRowID)
        try stepDone(delStmt)

        let insertSQL = """
        insert or ignore into device_supported_formats (
            id, device_id, sample_rate_hz, bit_depth, is_mixable, created_at, updated_at
        ) values (?, ?, ?, ?, ?, ?, ?);
        """
        for format in formats where [16, 24, 32].contains(format.bitDepth) && format.sampleRateHz > 0 {
            let stmt = try prepare(insertSQL)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: UUID().uuidString)
            bindText(stmt, index: 2, value: deviceRowID)
            sqlite3_bind_int(stmt, 3, Int32(format.sampleRateHz))
            sqlite3_bind_int(stmt, 4, Int32(format.bitDepth))
            sqlite3_bind_int(stmt, 5, format.isMixable ? 1 : 0)
            bindText(stmt, index: 6, value: now)
            bindText(stmt, index: 7, value: now)
            try stepDone(stmt)
        }
    }

    private func loadSupportedFormats(deviceRowID: String) throws -> [SupportedAudioFormat] {
        let sql = """
        select sample_rate_hz, bit_depth, is_mixable
        from device_supported_formats
        where device_id = ?
        order by sample_rate_hz asc, bit_depth asc;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: deviceRowID)

        var formats: [SupportedAudioFormat] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            formats.append(
                SupportedAudioFormat(
                    sampleRateHz: Int(sqlite3_column_int(stmt, 0)),
                    bitDepth: Int(sqlite3_column_int(stmt, 1)),
                    isMixable: sqlite3_column_int(stmt, 2) == 1
                )
            )
        }
        return formats
    }

    private func deviceRowID(forUID uid: String) throws -> String? {
        let sql = "select id from audio_devices where owner_account = ? and device_uid = ? limit 1;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: ownerAccount)
        bindText(stmt, index: 2, value: uid)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return columnText(stmt, index: 0)
    }

    private func withTransaction(_ body: () throws -> Void) throws {
        guard let db else { throw DatabaseError.openFailed("Database closed") }
        try Self.exec(db, sql: "begin immediate transaction;")
        do {
            try body()
            try Self.exec(db, sql: "commit;")
        } catch {
            try? Self.exec(db, sql: "rollback;")
            throw error
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let db else { throw DatabaseError.openFailed("Database closed") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        return stmt
    }

    private func stepDone(_ stmt: OpaquePointer) throws {
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "step error"
            throw DatabaseError.stepFailed(msg)
        }
    }

    private static func exec(_ db: OpaquePointer, sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQL exec error"
            sqlite3_free(errMsg)
            throw DatabaseError.stepFailed(msg)
        }
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            bindText(stmt, index: index, value: value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalInt(_ stmt: OpaquePointer, index: Int32, value: Int?) {
        if let value {
            sqlite3_bind_int(stmt, index, Int32(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private static func migratePreferencesColumnsIfNeeded(_ db: OpaquePointer) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "pragma table_info(app_preferences);", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return
        }
        defer { sqlite3_finalize(stmt) }

        var existingColumns = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let ptr = sqlite3_column_text(stmt, 1) {
                existingColumns.insert(String(cString: ptr))
            }
        }

        let additions: [(column: String, ddl: String)] = [
            (
                "auto_switch_paused",
                "alter table app_preferences add column auto_switch_paused integer not null default 0 check (auto_switch_paused in (0, 1));"
            ),
            (
                "max_sample_rate_hz",
                "alter table app_preferences add column max_sample_rate_hz integer;"
            ),
            (
                "multi_player_detection_enabled",
                "alter table app_preferences add column multi_player_detection_enabled integer not null default 1 check (multi_player_detection_enabled in (0, 1));"
            )
        ]

        for (column, ddl) in additions where !existingColumns.contains(column) {
            try exec(db, sql: ddl)
        }
    }

    private func columnText(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: ptr)
    }

    private func columnInt(_ stmt: OpaquePointer, index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else {
            return nil
        }
        return Int(sqlite3_column_int(stmt, index))
    }
}
