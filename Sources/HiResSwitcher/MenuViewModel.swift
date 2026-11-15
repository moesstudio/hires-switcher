import AppKit
import Foundation
import HiResCore
import HiResDesignSystem
import Observation

/// Screen routes inside the menu bar popover (`S02`–`S08`).
public enum MenuRoute: Equatable, Sendable {
    case main
    case outputDevices
    case rateControl
    case history
    case scripting
    case about
    case permissions
}

/// View model bridging `SwitchCoordinator` state to all menu bar screens (`S01`–`S06`).
@MainActor
@Observable
public final class MenuViewModel {
    public var snapshot: AppStatusSnapshot
    public var route: MenuRoute = .main
    public var highlightedIndex: Int?
    public var isMenuOpen: Bool = false

    private let coordinator: SwitchCoordinator?
    private let onRequestQuit: (() -> Void)?
    private let onClosePopover: (() -> Void)?
    public var onSnapshotUpdated: (() -> Void)?
    private var snapshotTask: Task<Void, Never>?

    public init(
        coordinator: SwitchCoordinator? = nil,
        initialSnapshot: AppStatusSnapshot = AppStatusSnapshot(),
        onRequestQuit: (() -> Void)? = nil,
        onClosePopover: (() -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.snapshot = initialSnapshot
        self.onRequestQuit = onRequestQuit
        self.onClosePopover = onClosePopover
    }

    public func bindStream() {
        guard let coordinator else { return }
        snapshotTask?.cancel()
        snapshotTask = Task { [weak self] in
            for await next in coordinator.snapshots {
                guard let self, !Task.isCancelled else { break }
                self.snapshot = next
                self.onSnapshotUpdated?()
            }
        }
    }

    public func unbind() {
        snapshotTask?.cancel()
        snapshotTask = nil
    }

    // MARK: - Derived Presentation State (`S01`, `S02`)

    public var statusBarBadgeVariant: MenuBarBadgeVariant {
        let prefs = snapshot.preferences
        if !prefs.showSampleRateInMenuBar {
            return .iconOnly
        }
        guard snapshot.latestSampleRateHz > 0 else {
            return .idle
        }
        let khz = AudioFormatting.kHzString(forHz: snapshot.latestSampleRateHz)
        if prefs.bitDepthSwitchingEnabled {
            let depthText = AudioFormatting.bitDepthBadgeText(bitDepth: snapshot.latestBitDepth, enabled: true) ?? "? bits"
            return .rateAndBitDepth(
                khzText: khz,
                bitDepthText: depthText,
                isWarning: snapshot.latestBitDepth == nil
            )
        }
        return .rateOnly(khzText: khz)
    }

    public var headerRateText: String {
        AudioFormatting.kHzString(forHz: snapshot.latestSampleRateHz)
    }

    public var headerDeviceSubtitle: String {
        if let err = snapshot.deviceErrorMessage, snapshot.activeDevice == nil {
            return err
        }
        guard let name = snapshot.activeDevice?.name else {
            return "No Output Device"
        }
        if snapshot.preferences.autoSwitchPaused {
            return "\(name) · Auto-Switch Paused"
        }
        if let sourceApp = snapshot.recentSourceApp, !sourceApp.isEmpty {
            return "\(name) · \(sourceApp)"
        }
        return name
    }

    public var headerBitDepthBadge: String? {
        if snapshot.preferences.autoSwitchPaused {
            if let depth = AudioFormatting.bitDepthBadgeText(
                bitDepth: snapshot.latestBitDepth,
                enabled: snapshot.preferences.bitDepthSwitchingEnabled
            ) {
                return "\(depth) · Paused"
            }
            return "Paused"
        }
        guard snapshot.latestSampleRateHz > 0 else { return nil }
        if let depth = AudioFormatting.bitDepthBadgeText(
            bitDepth: snapshot.latestBitDepth,
            enabled: snapshot.preferences.bitDepthSwitchingEnabled
        ) {
            return depth
        }
        if snapshot.lastResolutionStrategy == .integerMultiple {
            return "Integer Multiple"
        }
        if snapshot.lastResolutionStrategy == .nearestHigher || snapshot.lastResolutionStrategy == .nearestAvailable {
            return "Nearest Rate"
        }
        return nil
    }

    public var headerStatusKind: RateDeviceHeaderView.StatusKind {
        if snapshot.activeDevice == nil {
            return .missingDevice
        }
        if snapshot.preferences.autoSwitchPaused {
            return .fallbackWarning
        }
        if snapshot.latestSampleRateHz <= 0 {
            return .idle
        }
        if snapshot.preferences.bitDepthSwitchingEnabled && snapshot.latestBitDepth == nil {
            return .fallbackWarning
        }
        if snapshot.lastResolutionStrategy == .nearestHigher || snapshot.lastResolutionStrategy == .nearestAvailable {
            return .fallbackWarning
        }
        return .matched
    }

    public var rateControlRowTitle: String {
        if let cap = snapshot.preferences.maxSampleRateHz, cap > 0 {
            return "Sample Rate & Cap (\(AudioFormatting.kHzString(forHz: cap)))"
        }
        return "Sample Rate & Cap"
    }

    public var supportedSampleRatesForActiveDevice: [Int] {
        let rates = snapshot.activeDevice?.supportedFormats.map(\.sampleRateHz) ?? []
        let sorted = Array(Set(rates)).sorted()
        return sorted.isEmpty ? [44_100, 48_000, 88_200, 96_000, 176_400, 192_000] : sorted
    }

    public static func loadBrandIconImage() -> NSImage? {
        if let url = Bundle.main.url(forResource: "AppIconPreview", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        let bundleName = "HiResSwitcher_HiResSwitcher.bundle"
        let candidateRoots: [URL?] = [
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
            Bundle.main.bundleURL.deletingLastPathComponent(),
            Bundle(for: MenuViewModel.self).bundleURL,
            Bundle(for: MenuViewModel.self).bundleURL.deletingLastPathComponent()
        ]
        for root in candidateRoots.compactMap({ $0 }) {
            let resourceBundleURL = root.appendingPathComponent(bundleName)
            if let resourceBundle = Bundle(url: resourceBundleURL),
               let url = resourceBundle.url(forResource: "AppIconPreview", withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                return image
            }
        }
        return NSApp?.applicationIconImage
    }

    public var appVersionDisplay: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "Version \(short) (\(build))"
    }

    // MARK: - Actions

    public func navigate(to nextRoute: MenuRoute) {
        route = nextRoute
        highlightedIndex = nil
    }

    public func navigateBack() {
        route = .main
        highlightedIndex = nil
    }

    public func toggleShowSampleRate() {
        guard let coordinator else { return }
        Task { await coordinator.toggleShowSampleRate() }
    }

    public func toggleBitDepthSwitching() {
        guard let coordinator else { return }
        Task { await coordinator.toggleBitDepthSwitching() }
    }

    public func togglePreferSampleRateMultiples() {
        guard let coordinator else { return }
        Task { await coordinator.togglePreferSampleRateMultiples() }
    }

    public func toggleAutoSwitchPaused() {
        guard let coordinator else { return }
        Task { await coordinator.toggleAutoSwitchPaused() }
    }

    public func toggleMultiPlayerDetection() {
        guard let coordinator else { return }
        Task { await coordinator.toggleMultiPlayerDetection() }
    }

    public func setMaxSampleRateCeiling(_ ceilingHz: Int?) {
        guard let coordinator else { return }
        Task { await coordinator.setMaxSampleRateCeiling(ceilingHz) }
    }

    public func applyManualFormat(sampleRateHz: Int, bitDepth: Int? = nil) {
        guard let coordinator else { return }
        Task { await coordinator.applyManualFormat(sampleRateHz: sampleRateHz, bitDepth: bitDepth) }
    }

    public func toggleLaunchAtLogin() {
        guard let coordinator else { return }
        let target = !snapshot.preferences.launchAtLogin
        Task { await coordinator.setLaunchAtLogin(target) }
    }

    public func selectOutputDevice(uid: String?) {
        guard let coordinator else { return }
        Task { await coordinator.selectOutputDevice(uid: uid) }
    }

    public func chooseScript() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Choose Automation Script"
        panel.message = "Select an executable shell script starting with a #! shebang line."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let url = panel.url, let coordinator {
            Task { await coordinator.setSelectedScript(path: url.path) }
        }
    }

    public func clearSelectedScript() {
        guard let coordinator else { return }
        Task { await coordinator.setSelectedScript(path: nil) }
    }

    public func requestAutomationPermission() {
        guard let coordinator else { return }
        Task { await coordinator.requestAutomationPermission() }
    }

    public func openSystemSettingsAutomation() {
        LifecycleServices.openAutomationSystemSettings()
    }

    public func closePopover() {
        onClosePopover?()
    }

    public func quit() {
        onRequestQuit?()
    }

    // MARK: - Keyboard Navigation

    public func moveHighlight(delta: Int, itemCount: Int) {
        guard itemCount > 0 else { return }
        if let current = highlightedIndex {
            highlightedIndex = (current + delta + itemCount) % itemCount
        } else {
            highlightedIndex = delta >= 0 ? 0 : itemCount - 1
        }
    }
}
