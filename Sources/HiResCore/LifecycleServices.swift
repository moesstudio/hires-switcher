import AppKit
import CoreServices
import Foundation
import ServiceManagement

/// Thread-safe holder backing the AppleScript `get latest sample rate` `.sdef` command.
public final class LatestSampleRateStore: @unchecked Sendable {
    public static let shared = LatestSampleRateStore()
    private let lock = NSLock()
    private var latestRateHz: Int = -1

    public init() {}

    public func update(_ hz: Int) {
        lock.lock()
        latestRateHz = hz
        lock.unlock()
    }

    public func current() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return latestRateHz
    }
}

/// AppleScript command mapped in `HiResSwitcher.sdef` returning integer Hz or `-1`.
@objc(GetLatestSampleRateCommand)
public final class GetLatestSampleRateCommand: NSScriptCommand {
    public override func performDefaultImplementation() -> Any? {
        return NSNumber(value: LatestSampleRateStore.shared.current())
    }
}

/// Manages Launch at Login registration and TCC Automation status for Music.app.
public enum LifecycleServices {
    /// Checks current Login Item status via `SMAppService.mainApp`.
    public static func isLaunchAtLoginEnabled() -> Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Enables or disables Launch at Login via `SMAppService.mainApp`.
    @discardableResult
    public static func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
            return SMAppService.mainApp.status == .enabled
        } catch {
            return SMAppService.mainApp.status == .enabled
        }
    }

    /// Queries Automation TCC status for `com.apple.Music`, optionally prompting the user.
    public static func checkMusicAutomationPermission(askIfNeeded: Bool) -> AutomationPermissionStatus {
        guard let targetDescriptor = NSAppleEventDescriptor(bundleIdentifier: "com.apple.Music").aeDesc else {
            return .pending
        }
        let status = AEDeterminePermissionToAutomateTarget(
            targetDescriptor,
            typeWildCard,
            typeWildCard,
            askIfNeeded
        )
        switch status {
        case noErr:
            return .granted
        case OSStatus(errAEEventNotPermitted):
            return .denied
        default:
            return .pending
        }
    }

    /// Opens macOS Privacy & Security > Automation settings pane.
    @MainActor
    public static func openAutomationSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }
}
