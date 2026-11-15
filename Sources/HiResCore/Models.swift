import Foundation

/// Physical or virtual transport classification for a CoreAudio output device.
public enum AudioTransportType: String, Codable, Sendable, CaseIterable {
    case usb
    case builtIn = "built_in"
    case bluetooth
    case hdmiDisplayPort = "hdmi_displayport"
    case aggregate
    case virtual
    case airplay
    case unknown

    /// Compact label displayed in `DeviceRadioRowView` (`S03`).
    public var badgeLabel: String {
        switch self {
        case .usb: return "USB"
        case .builtIn: return "Built-in"
        case .bluetooth: return "BT"
        case .hdmiDisplayPort: return "HDMI"
        case .aggregate: return "Aggr"
        case .virtual: return "Virtual"
        case .airplay: return "AirPlay"
        case .unknown: return "Audio"
        }
    }
}

/// Menu bar status item rendering preference (`S01`).
public enum MenuBarDisplayMode: String, Codable, Sendable {
    case icon
    case rate
    case rateAndBitDepth = "rate_and_bit_depth"
}

/// Strategy used by `RateResolver` when mapping a track rate to DAC capabilities.
public enum ResolutionStrategy: String, Codable, Sendable {
    case exact
    case integerMultiple = "integer_multiple"
    case nearestHigher = "nearest_higher"
    case nearestAvailable = "nearest_available"
    case unchanged
}

/// Origin of a detected track format update.
public enum DetectionMethod: String, Codable, Sendable {
    case distributedNotification = "distributed_notification"
    case localFileHeader = "local_file_header"
    case oslogEvent = "oslog_event"
    case applescript
    case mediaRemote = "media_remote"
    case manual
}

/// Outcome of a CoreAudio switch attempt recorded in `switch_events`.
public enum SwitchStatus: String, Codable, Sendable {
    case applied
    case skipped
    case failed
}

/// Status of TCC Automation permission to `Music.app` (`S06`).
public enum AutomationPermissionStatus: String, Codable, Sendable {
    case pending
    case granted
    case denied
}

/// A discrete nominal sample rate and physical bit depth supported by an output device.
public struct SupportedAudioFormat: Hashable, Codable, Sendable {
    public let sampleRateHz: Int
    public let bitDepth: Int
    public let isMixable: Bool

    public init(sampleRateHz: Int, bitDepth: Int, isMixable: Bool = true) {
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.isMixable = isMixable
    }
}

/// A macOS CoreAudio output device enumerated by `CoreAudioEngine`.
public struct AudioOutputDevice: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let deviceUID: String
    public let coreAudioID: UInt32
    public let name: String
    public let transportType: AudioTransportType
    public let isSystemDefault: Bool
    public let isConnected: Bool
    public let currentSampleRateHz: Int
    public let currentBitDepth: Int?
    public let supportedFormats: [SupportedAudioFormat]

    public var maxSupportedRateHz: Int {
        supportedFormats.map(\.sampleRateHz).max() ?? currentSampleRateHz
    }

    public init(
        id: String? = nil,
        deviceUID: String,
        coreAudioID: UInt32,
        name: String,
        transportType: AudioTransportType,
        isSystemDefault: Bool,
        isConnected: Bool = true,
        currentSampleRateHz: Int,
        currentBitDepth: Int? = nil,
        supportedFormats: [SupportedAudioFormat]
    ) {
        self.id = id ?? deviceUID
        self.deviceUID = deviceUID
        self.coreAudioID = coreAudioID
        self.name = name
        self.transportType = transportType
        self.isSystemDefault = isSystemDefault
        self.isConnected = isConnected
        self.currentSampleRateHz = currentSampleRateHz
        self.currentBitDepth = currentBitDepth
        self.supportedFormats = supportedFormats
    }
}

/// Sample rate and optional bit depth detected from an audio source.
public struct TrackAudioFormat: Equatable, Codable, Sendable {
    public let sourceApp: String
    public let trackFingerprint: String
    public let sampleRateHz: Int
    public let bitDepth: Int?
    public let detectionMethod: DetectionMethod
    public let detectedAt: Date

    public init(
        sourceApp: String = "Apple Music",
        trackFingerprint: String,
        sampleRateHz: Int,
        bitDepth: Int? = nil,
        detectionMethod: DetectionMethod,
        detectedAt: Date = Date()
    ) {
        self.sourceApp = sourceApp
        self.trackFingerprint = trackFingerprint
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.detectionMethod = detectionMethod
        self.detectedAt = detectedAt
    }
}

/// Persisted user preferences mirroring `app_preferences` in SQLite.
public struct AppPreferences: Equatable, Codable, Sendable {
    public let id: String
    public let ownerAccount: String
    public var showSampleRateInMenuBar: Bool
    public var bitDepthSwitchingEnabled: Bool
    public var preferSampleRateMultiples: Bool
    public var launchAtLogin: Bool
    public var selectedDeviceUID: String?
    public var selectedScriptPath: String?
    public var scriptTimeoutMs: Int
    public var autoSwitchPaused: Bool
    public var maxSampleRateHz: Int?
    public var multiPlayerDetectionEnabled: Bool

    public var effectiveDisplayMode: MenuBarDisplayMode {
        if !showSampleRateInMenuBar {
            return .icon
        }
        return bitDepthSwitchingEnabled ? .rateAndBitDepth : .rate
    }

    public init(
        id: String = UUID().uuidString,
        ownerAccount: String = "local",
        showSampleRateInMenuBar: Bool = false,
        bitDepthSwitchingEnabled: Bool = false,
        preferSampleRateMultiples: Bool = false,
        launchAtLogin: Bool = false,
        selectedDeviceUID: String? = nil,
        selectedScriptPath: String? = nil,
        scriptTimeoutMs: Int = 5000,
        autoSwitchPaused: Bool = false,
        maxSampleRateHz: Int? = nil,
        multiPlayerDetectionEnabled: Bool = true
    ) {
        self.id = id
        self.ownerAccount = ownerAccount
        self.showSampleRateInMenuBar = showSampleRateInMenuBar
        self.bitDepthSwitchingEnabled = bitDepthSwitchingEnabled
        self.preferSampleRateMultiples = preferSampleRateMultiples
        self.launchAtLogin = launchAtLogin
        self.selectedDeviceUID = selectedDeviceUID
        self.selectedScriptPath = selectedScriptPath
        self.scriptTimeoutMs = scriptTimeoutMs
        self.autoSwitchPaused = autoSwitchPaused
        self.maxSampleRateHz = maxSampleRateHz
        self.multiPlayerDetectionEnabled = multiPlayerDetectionEnabled
    }
}

/// Recorded hardware switching event stored in `switch_events`.
public struct SwitchEventRecord: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let trackID: String?
    public let deviceUID: String
    public let previousRateHz: Int
    public let requestedRateHz: Int
    public let appliedRateHz: Int
    public let requestedBitDepth: Int?
    public let appliedBitDepth: Int?
    public let strategy: ResolutionStrategy
    public let status: SwitchStatus
    public let errorCode: String?
    public let scriptInvoked: Bool
    public let scriptExitCode: Int32?
    public let durationMs: Int
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        trackID: String? = nil,
        deviceUID: String,
        previousRateHz: Int,
        requestedRateHz: Int,
        appliedRateHz: Int,
        requestedBitDepth: Int? = nil,
        appliedBitDepth: Int? = nil,
        strategy: ResolutionStrategy,
        status: SwitchStatus,
        errorCode: String? = nil,
        scriptInvoked: Bool = false,
        scriptExitCode: Int32? = nil,
        durationMs: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.trackID = trackID
        self.deviceUID = deviceUID
        self.previousRateHz = previousRateHz
        self.requestedRateHz = requestedRateHz
        self.appliedRateHz = appliedRateHz
        self.requestedBitDepth = requestedBitDepth
        self.appliedBitDepth = appliedBitDepth
        self.strategy = strategy
        self.status = status
        self.errorCode = errorCode
        self.scriptInvoked = scriptInvoked
        self.scriptExitCode = scriptExitCode
        self.durationMs = durationMs
        self.createdAt = createdAt
    }
}

/// Concise view model entry for recent hardware switches shown in the menu history drawer.
public struct SwitchHistoryItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let createdAt: String
    public let sourceApp: String
    public let trackTitle: String
    public let deviceName: String
    public let previousRateHz: Int
    public let requestedRateHz: Int
    public let appliedRateHz: Int
    public let appliedBitDepth: Int?
    public let strategy: ResolutionStrategy
    public let status: SwitchStatus
    public let durationMs: Int

    public init(
        id: String,
        createdAt: String,
        sourceApp: String,
        trackTitle: String,
        deviceName: String,
        previousRateHz: Int,
        requestedRateHz: Int,
        appliedRateHz: Int,
        appliedBitDepth: Int? = nil,
        strategy: ResolutionStrategy,
        status: SwitchStatus,
        durationMs: Int
    ) {
        self.id = id
        self.createdAt = createdAt
        self.sourceApp = sourceApp
        self.trackTitle = trackTitle
        self.deviceName = deviceName
        self.previousRateHz = previousRateHz
        self.requestedRateHz = requestedRateHz
        self.appliedRateHz = appliedRateHz
        self.appliedBitDepth = appliedBitDepth
        self.strategy = strategy
        self.status = status
        self.durationMs = durationMs
    }
}

/// Consolidated read-only UI snapshot published to the menu bar & popover (`S01`–`S06`).
public struct AppStatusSnapshot: Equatable, Sendable {
    public let latestSampleRateHz: Int
    public let latestBitDepth: Int?
    public let activeDevice: AudioOutputDevice?
    public let availableDevices: [AudioOutputDevice]
    public let preferences: AppPreferences
    public let lastResolutionStrategy: ResolutionStrategy?
    public let automationPermission: AutomationPermissionStatus
    public let scriptErrorMessage: String?
    public let deviceErrorMessage: String?
    public let recentTrackFingerprint: String?
    public let recentSourceApp: String?
    public let recentSwitches: [SwitchHistoryItem]

    public init(
        latestSampleRateHz: Int = -1,
        latestBitDepth: Int? = nil,
        activeDevice: AudioOutputDevice? = nil,
        availableDevices: [AudioOutputDevice] = [],
        preferences: AppPreferences = AppPreferences(),
        lastResolutionStrategy: ResolutionStrategy? = nil,
        automationPermission: AutomationPermissionStatus = .pending,
        scriptErrorMessage: String? = nil,
        deviceErrorMessage: String? = nil,
        recentTrackFingerprint: String? = nil,
        recentSourceApp: String? = nil,
        recentSwitches: [SwitchHistoryItem] = []
    ) {
        self.latestSampleRateHz = latestSampleRateHz
        self.latestBitDepth = latestBitDepth
        self.activeDevice = activeDevice
        self.availableDevices = availableDevices
        self.preferences = preferences
        self.lastResolutionStrategy = lastResolutionStrategy
        self.automationPermission = automationPermission
        self.scriptErrorMessage = scriptErrorMessage
        self.deviceErrorMessage = deviceErrorMessage
        self.recentTrackFingerprint = recentTrackFingerprint
        self.recentSourceApp = recentSourceApp
        self.recentSwitches = recentSwitches
    }
}

/// Formats an integer Hz sample rate (or `-1` sentinel) for consistent tabular display.
public enum AudioFormatting {
    public static func kHzString(forHz hz: Int) -> String {
        guard hz > 0 else { return "-- kHz" }
        let khz = Double(hz) / 1000.0
        return String(format: "%.1f kHz", khz)
    }

    public static func bitDepthBadgeText(bitDepth: Int?, enabled: Bool) -> String? {
        guard enabled else { return nil }
        if let bitDepth {
            return "\(bitDepth)-bit"
        }
        return "? bits"
    }

    public static func iso8601UTC(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}
