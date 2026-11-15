import HiResCore
import HiResDesignSystem
import SwiftUI

/// Root router hosting screens `S02` through `S06` inside the status bar popover.
public struct MenuPopoverRootView: View {
    @Bindable public var viewModel: MenuViewModel

    public init(viewModel: MenuViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        Group {
            switch viewModel.route {
            case .main:
                MainMenuScreenView(viewModel: viewModel)
            case .outputDevices:
                OutputDevicesScreenView(viewModel: viewModel)
            case .rateControl:
                RateControlScreenView(viewModel: viewModel)
            case .history:
                SwitchHistoryScreenView(viewModel: viewModel)
            case .scripting:
                ScriptingScreenView(viewModel: viewModel)
            case .about:
                AboutScreenView(viewModel: viewModel)
            case .permissions:
                PermissionsScreenView(viewModel: viewModel)
            }
        }
        .focusable()
        .onKeyPress(.escape) {
            if viewModel.route != .main {
                viewModel.navigateBack()
            } else {
                viewModel.closePopover()
            }
            return .handled
        }
        .onKeyPress(.leftArrow) {
            if viewModel.route != .main {
                viewModel.navigateBack()
                return .handled
            }
            return .ignored
        }
    }
}

/// Shared back navigation header for subviews (`S03`–`S06`).
private struct SubmenuHeaderBar: View {
    let title: String
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: DesignSpacing.s2) {
            Button(action: onBack) {
                HStack(spacing: DesignSpacing.s1) {
                    Image(systemName: "chevron.left")
                        .font(DesignTypography.xs)
                    Text("Back")
                        .font(DesignTypography.xs)
                }
                .foregroundStyle(DesignColors.accent)
                .padding(.horizontal, DesignSpacing.s1)
                .frame(height: DesignLayout.statusBarHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text(title)
                .font(DesignTypography.smMedium)
                .foregroundStyle(DesignColors.text)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, DesignSpacing.s1)
    }
}

/// `S02` — Main Dropdown Menu screen.
public struct MainMenuScreenView: View {
    public static let itemCount = 13

    @Bindable public var viewModel: MenuViewModel

    public init(viewModel: MenuViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        MenuContainer(width: DesignLayout.menuWidth) {
            RateDeviceHeaderView(
                rateText: viewModel.headerRateText,
                bitDepthText: viewModel.headerBitDepthBadge,
                deviceName: viewModel.headerDeviceSubtitle,
                statusKind: viewModel.headerStatusKind
            )

            MenuDivider()

            MenuToggleRowView(
                title: "Pause Auto-Switching",
                isChecked: viewModel.snapshot.preferences.autoSwitchPaused,
                isHighlighted: viewModel.highlightedIndex == 0,
                action: viewModel.toggleAutoSwitchPaused
            )
            MenuToggleRowView(
                title: "Show Sample Rate",
                isChecked: viewModel.snapshot.preferences.showSampleRateInMenuBar,
                isHighlighted: viewModel.highlightedIndex == 1,
                action: viewModel.toggleShowSampleRate
            )
            MenuToggleRowView(
                title: "Match Bit Depth",
                isChecked: viewModel.snapshot.preferences.bitDepthSwitchingEnabled,
                isHighlighted: viewModel.highlightedIndex == 2,
                action: viewModel.toggleBitDepthSwitching
            )
            MenuToggleRowView(
                title: "Prefer Integer Multiples",
                isChecked: viewModel.snapshot.preferences.preferSampleRateMultiples,
                isHighlighted: viewModel.highlightedIndex == 3,
                action: viewModel.togglePreferSampleRateMultiples
            )
            MenuToggleRowView(
                title: "Multi-Player FLAC / Audio",
                isChecked: viewModel.snapshot.preferences.multiPlayerDetectionEnabled,
                isHighlighted: viewModel.highlightedIndex == 4,
                action: viewModel.toggleMultiPlayerDetection
            )
            MenuToggleRowView(
                title: "Launch at Login",
                isChecked: viewModel.snapshot.preferences.launchAtLogin,
                isHighlighted: viewModel.highlightedIndex == 5,
                action: viewModel.toggleLaunchAtLogin
            )

            MenuDivider()

            SubmenuParentRowView(
                title: viewModel.rateControlRowTitle,
                isHighlighted: viewModel.highlightedIndex == 6
            ) {
                viewModel.navigate(to: .rateControl)
            }
            SubmenuParentRowView(
                title: "Output Device",
                isHighlighted: viewModel.highlightedIndex == 7
            ) {
                viewModel.navigate(to: .outputDevices)
            }
            SubmenuParentRowView(
                title: "Switch History",
                isHighlighted: viewModel.highlightedIndex == 8
            ) {
                viewModel.navigate(to: .history)
            }
            SubmenuParentRowView(
                title: "Automation Script",
                isHighlighted: viewModel.highlightedIndex == 9
            ) {
                viewModel.navigate(to: .scripting)
            }
            SubmenuParentRowView(
                title: "Permissions & Setup",
                isHighlighted: viewModel.highlightedIndex == 10
            ) {
                viewModel.navigate(to: .permissions)
            }
            SubmenuParentRowView(
                title: "About HiRes Switcher",
                isHighlighted: viewModel.highlightedIndex == 11
            ) {
                viewModel.navigate(to: .about)
            }

            MenuDivider()

            ActionMenuRowView(
                "Quit HiRes Switcher",
                isHighlighted: viewModel.highlightedIndex == 12,
                action: viewModel.quit
            )
        }
        .onKeyPress(.downArrow) {
            viewModel.moveHighlight(delta: 1, itemCount: Self.itemCount)
            return .handled
        }
        .onKeyPress(.upArrow) {
            viewModel.moveHighlight(delta: -1, itemCount: Self.itemCount)
            return .handled
        }
        .onKeyPress(.return) {
            activateHighlightedRow()
            return .handled
        }
        .onKeyPress(.rightArrow) {
            openHighlightedSubmenu()
            return .handled
        }
    }

    private func activateHighlightedRow() {
        switch viewModel.highlightedIndex {
        case 0: viewModel.toggleAutoSwitchPaused()
        case 1: viewModel.toggleShowSampleRate()
        case 2: viewModel.toggleBitDepthSwitching()
        case 3: viewModel.togglePreferSampleRateMultiples()
        case 4: viewModel.toggleMultiPlayerDetection()
        case 5: viewModel.toggleLaunchAtLogin()
        case 6: viewModel.navigate(to: .rateControl)
        case 7: viewModel.navigate(to: .outputDevices)
        case 8: viewModel.navigate(to: .history)
        case 9: viewModel.navigate(to: .scripting)
        case 10: viewModel.navigate(to: .permissions)
        case 11: viewModel.navigate(to: .about)
        case 12: viewModel.quit()
        default: break
        }
    }

    private func openHighlightedSubmenu() {
        switch viewModel.highlightedIndex {
        case 6: viewModel.navigate(to: .rateControl)
        case 7: viewModel.navigate(to: .outputDevices)
        case 8: viewModel.navigate(to: .history)
        case 9: viewModel.navigate(to: .scripting)
        case 10: viewModel.navigate(to: .permissions)
        case 11: viewModel.navigate(to: .about)
        default: break
        }
    }
}

/// `S03` — CoreAudio Output Device selection submenu.
public struct OutputDevicesScreenView: View {
    @Bindable public var viewModel: MenuViewModel

    public init(viewModel: MenuViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let selectedUID = viewModel.snapshot.preferences.selectedDeviceUID
        let devices = viewModel.snapshot.availableDevices

        MenuContainer(width: DesignLayout.menuWidth) {
            SubmenuHeaderBar(title: "Output Device", onBack: viewModel.navigateBack)
            MenuDivider()

            DeviceRadioRowView(
                name: "Follow System Default",
                transportLabel: "Auto",
                isSelected: selectedUID == nil,
                isConnected: true
            ) {
                viewModel.selectOutputDevice(uid: nil)
            }

            if devices.isEmpty {
                MutedPathReadoutView(pathText: "No CoreAudio output devices detected", isError: true)
            } else if devices.count > DesignLayout.maxInlineDeviceRows {
                ScrollView(.vertical) {
                    deviceRows(devices: devices, selectedUID: selectedUID)
                }
                .frame(height: DesignLayout.maxDeviceListHeight)
            } else {
                deviceRows(devices: devices, selectedUID: selectedUID)
            }
        }
    }

    @ViewBuilder
    private func deviceRows(devices: [AudioOutputDevice], selectedUID: String?) -> some View {
        VStack(alignment: .leading, spacing: DesignSpacing.s0) {
            ForEach(devices) { device in
                DeviceRadioRowView(
                    name: device.name,
                    transportLabel: device.transportType.badgeLabel,
                    isSelected: selectedUID == device.deviceUID,
                    isConnected: device.isConnected
                ) {
                    viewModel.selectOutputDevice(uid: device.deviceUID)
                }
            }
        }
    }
}

/// `S04` — Shell script automation hook view.
public struct ScriptingScreenView: View {
    @Bindable public var viewModel: MenuViewModel

    public init(viewModel: MenuViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let scriptPath = viewModel.snapshot.preferences.selectedScriptPath
        let errorMessage = viewModel.snapshot.scriptErrorMessage

        MenuContainer(width: DesignLayout.menuWidth) {
            SubmenuHeaderBar(title: "Automation Script", onBack: viewModel.navigateBack)
            MenuDivider()

            ActionMenuRowView("Choose Script...", action: viewModel.chooseScript)
            ActionMenuRowView(
                "Clear Selection",
                isDisabled: scriptPath == nil,
                action: viewModel.clearSelectedScript
            )

            MenuDivider()

            if let scriptPath {
                MutedPathReadoutView(pathText: scriptPath, isError: false)
            } else {
                MutedPathReadoutView(pathText: "No script selected", isError: false)
            }

            if let errorMessage {
                MutedPathReadoutView(pathText: errorMessage, isError: true)
            }

            Text("Runs on launch and rate change with Hz as argument $1.")
                .font(DesignTypography.xs)
                .foregroundStyle(DesignColors.textMuted)
                .padding(.horizontal, DesignSpacing.s2)
                .padding(.bottom, DesignSpacing.s1)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// `S05` — Clean-room About & AppleScript info view.
public struct AboutScreenView: View {
    @Bindable public var viewModel: MenuViewModel

    public init(viewModel: MenuViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        MenuContainer(width: DesignLayout.menuWidth) {
            SubmenuHeaderBar(title: "About HiRes Switcher", onBack: viewModel.navigateBack)
            MenuDivider()

            VStack(alignment: .leading, spacing: DesignSpacing.s2) {
                HStack(spacing: DesignSpacing.s3) {
                    if let iconImage = MenuViewModel.loadBrandIconImage() {
                        Image(nsImage: iconImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 48, height: 48)
                    } else {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 28))
                            .foregroundStyle(DesignColors.accent)
                            .frame(width: 48, height: 48)
                    }

                    VStack(alignment: .leading, spacing: DesignSpacing.s1) {
                        Text("HiRes Switcher")
                            .font(DesignTypography.lg)
                            .foregroundStyle(DesignColors.text)

                        Text(viewModel.appVersionDisplay)
                            .font(DesignTypography.xs)
                            .foregroundStyle(DesignColors.textMuted)
                    }
                }

                Text("Zero-polling CoreAudio sample rate and bit-depth matching for external DACs.")
                    .font(DesignTypography.sm)
                    .foregroundStyle(DesignColors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Copyright © 2026 Ujang Mustamar · MIT License")
                    .font(DesignTypography.xs)
                    .foregroundStyle(DesignColors.textMuted)
            }
            .padding(.horizontal, DesignSpacing.s2)

            MenuDivider()

            VStack(alignment: .leading, spacing: DesignSpacing.s1) {
                Text("AppleScript Command")
                    .font(DesignTypography.xs)
                    .foregroundStyle(DesignColors.text)
                    .padding(.horizontal, DesignSpacing.s2)

                MutedPathReadoutView(pathText: "get latest sample rate")
            }
            .padding(.bottom, DesignSpacing.s1)
        }
    }
}

/// `S07` — Manual sample rate override and ceiling cap configuration.
public struct RateControlScreenView: View {
    @Bindable public var viewModel: MenuViewModel

    private let ceilingOptions: [(label: String, hz: Int?)] = [
        ("Unlimited Ceiling", nil),
        ("Cap at 192.0 kHz", 192_000),
        ("Cap at 96.0 kHz", 96_000),
        ("Cap at 48.0 kHz", 48_000)
    ]

    public init(viewModel: MenuViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let currentCap = viewModel.snapshot.preferences.maxSampleRateHz
        let rates = viewModel.supportedSampleRatesForActiveDevice

        MenuContainer(width: DesignLayout.menuWidth) {
            SubmenuHeaderBar(title: "Sample Rate & Cap", onBack: viewModel.navigateBack)
            MenuDivider()

            Text("Auto-Switch Ceiling")
                .font(DesignTypography.xs)
                .foregroundStyle(DesignColors.textMuted)
                .padding(.horizontal, DesignSpacing.s2)

            ForEach(ceilingOptions, id: \.label) { option in
                DeviceRadioRowView(
                    name: option.label,
                    transportLabel: option.hz == nil ? "Native" : "Max",
                    isSelected: currentCap == option.hz,
                    isConnected: true
                ) {
                    viewModel.setMaxSampleRateCeiling(option.hz)
                }
            }

            MenuDivider()

            Text("Manual Rate Override")
                .font(DesignTypography.xs)
                .foregroundStyle(DesignColors.textMuted)
                .padding(.horizontal, DesignSpacing.s2)

            if rates.count > 5 {
                ScrollView(.vertical) {
                    rateRows(rates)
                }
                .frame(height: 165)
            } else {
                rateRows(rates)
            }
        }
    }

    @ViewBuilder
    private func rateRows(_ rates: [Int]) -> some View {
        VStack(alignment: .leading, spacing: DesignSpacing.s0) {
            ForEach(rates, id: \.self) { rateHz in
                DeviceRadioRowView(
                    name: AudioFormatting.kHzString(forHz: rateHz),
                    transportLabel: "Apply",
                    isSelected: viewModel.snapshot.latestSampleRateHz == rateHz,
                    isConnected: true
                ) {
                    viewModel.applyManualFormat(sampleRateHz: rateHz)
                }
            }
        }
    }
}

/// `S08` — Recent hardware switch event audit history drawer.
public struct SwitchHistoryScreenView: View {
    @Bindable public var viewModel: MenuViewModel

    public init(viewModel: MenuViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let items = viewModel.snapshot.recentSwitches

        MenuContainer(width: DesignLayout.popoverMaxWidth) {
            SubmenuHeaderBar(title: "Switch History", onBack: viewModel.navigateBack)
            MenuDivider()

            if items.isEmpty {
                MutedPathReadoutView(pathText: "No sample rate switches recorded yet")
            } else if items.count > 4 {
                ScrollView(.vertical) {
                    historyRows(items)
                }
                .frame(height: DesignLayout.maxDeviceListHeight)
            } else {
                historyRows(items)
            }
        }
    }

    @ViewBuilder
    private func historyRows(_ items: [SwitchHistoryItem]) -> some View {
        VStack(alignment: .leading, spacing: DesignSpacing.s2) {
            ForEach(items) { item in
                historyRow(item)
            }
        }
        .padding(.horizontal, DesignSpacing.s2)
        .padding(.vertical, DesignSpacing.s1)
    }

    private func historyRow(_ item: SwitchHistoryItem) -> some View {
        let depthSuffix = item.appliedBitDepth.map { " · \($0)-bit" } ?? ""
        return VStack(alignment: .leading, spacing: DesignSpacing.s1) {
            HStack(spacing: DesignSpacing.s2) {
                Text(item.sourceApp)
                    .font(DesignTypography.xs)
                    .foregroundStyle(item.status == .applied ? DesignColors.accent : DesignColors.warning)
                Spacer()
                Text("\(AudioFormatting.kHzString(forHz: item.appliedRateHz))\(depthSuffix)")
                    .font(DesignTypography.xsMono)
                    .foregroundStyle(DesignColors.text)
            }

            HStack(spacing: DesignSpacing.s2) {
                Text(formattedTrackTitle(item.trackTitle))
                    .font(DesignTypography.xs)
                    .foregroundStyle(DesignColors.textMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                Text("\(item.durationMs) ms")
                    .font(DesignTypography.xsMono)
                    .foregroundStyle(DesignColors.textMuted)
            }
        }
        .padding(.vertical, DesignSpacing.s1)
    }

    private func formattedTrackTitle(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "::", with: " — ")
        return cleaned.isEmpty ? "System Stream" : cleaned
    }
}

/// `S06` — Guided permissions & login onboarding view.
public struct PermissionsScreenView: View {
    @Bindable public var viewModel: MenuViewModel

    public init(viewModel: MenuViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        MenuContainer(width: DesignLayout.popoverMaxWidth) {
            SubmenuHeaderBar(title: "Permissions & Setup", onBack: viewModel.navigateBack)
            MenuDivider()

            PermissionPromptCardView(
                title: "Local File Detection",
                description: "Read local track paths from Apple Music so file headers set your DAC rate cleanly.",
                state: cardState(viewModel.snapshot.automationPermission),
                width: nil,
                onPrimaryAction: {
                    if viewModel.snapshot.automationPermission == .denied {
                        viewModel.openSystemSettingsAutomation()
                    } else {
                        viewModel.requestAutomationPermission()
                    }
                },
                onSecondaryAction: viewModel.navigateBack
            )

            MenuDivider()

            MenuToggleRowView(
                title: "Launch at Login",
                isChecked: viewModel.snapshot.preferences.launchAtLogin,
                action: viewModel.toggleLaunchAtLogin
            )
        }
    }

    private func cardState(_ status: AutomationPermissionStatus) -> PermissionPromptCardView.PermissionState {
        switch status {
        case .pending: return .pending
        case .granted: return .granted
        case .denied: return .denied
        }
    }
}
