import SwiftUI

/// Isolated showcase of all design system primitives in Light and Dark appearances.
public struct DesignSystemShowcaseView: View {
    public init() {}

    public var body: some View {
        HStack(alignment: .top, spacing: DesignSpacing.s5) {
            ShowcaseColumn(title: "Light Appearance")
                .environment(\.colorScheme, .light)

            ShowcaseColumn(title: "Dark Appearance")
                .environment(\.colorScheme, .dark)
        }
        .padding(DesignSpacing.s5)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct ShowcaseColumn: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSpacing.s4) {
            Text(title)
                .font(DesignTypography.lg)
                .foregroundStyle(DesignColors.text)

            // Status Bar Variants (S01)
            HStack(spacing: DesignSpacing.s2) {
                MenuBarStatusBadge(variant: .iconOnly)
                MenuBarStatusBadge(variant: .rateOnly(khzText: "192.0 kHz"), isMenuOpen: true)
                MenuBarStatusBadge(variant: .rateAndBitDepth(khzText: "96.0 kHz", bitDepthText: "24-bit", isWarning: false))
                MenuBarStatusBadge(variant: .idle)
            }
            .padding(DesignSpacing.s2)
            .background(RoundedRectangle(cornerRadius: DesignRadius.md).fill(DesignColors.surface))
            .overlay(RoundedRectangle(cornerRadius: DesignRadius.md).stroke(DesignColors.border, lineWidth: 1))

            // Menu Container + Header + Rows (S02, S03, S04)
            HStack(alignment: .top, spacing: DesignSpacing.s3) {
                MenuContainer {
                    RateDeviceHeaderView(
                        rateText: "192.0 kHz",
                        bitDepthText: "24-bit",
                        deviceName: "USB Hi-Res DAC",
                        statusKind: .matched
                    )
                    MenuDivider()
                    MenuToggleRowView(title: "Show Sample Rate", isChecked: true, isHighlighted: true)
                    MenuToggleRowView(title: "Bit Depth Switching", isChecked: true)
                    MenuToggleRowView(title: "Prefer Rate Multiples", isChecked: false)
                    MenuToggleRowView(title: "Launch at Login", isChecked: true)
                    MenuDivider()
                    SubmenuParentRowView(title: "Output Device")
                    SubmenuParentRowView(title: "Automation Script")
                    SubmenuParentRowView(title: "About HiRes Switcher")
                    MenuDivider()
                    ActionMenuRowView("Quit HiRes Switcher")
                }

                VStack(alignment: .leading, spacing: DesignSpacing.s3) {
                    // Submenu Devices + Scripting (S03, S04)
                    MenuContainer(width: 240) {
                        DeviceRadioRowView(name: "Follow System Default", transportLabel: "Auto", isSelected: false)
                        DeviceRadioRowView(name: "USB Hi-Res DAC", transportLabel: "USB", isSelected: true)
                        DeviceRadioRowView(name: "Studio Monitor BT", transportLabel: "BT", isSelected: false, isConnected: false)
                        MenuDivider()
                        MutedPathReadoutView(pathText: "/Users/audio/bin/on-rate-change.sh")
                        MutedPathReadoutView(pathText: "Permission denied (+x missing)", isError: true)
                    }

                    // Action Buttons
                    HStack(spacing: DesignSpacing.s2) {
                        HiResButton("Choose Script...", variant: .primary)
                        HiResButton("Clear", variant: .secondary)
                        HiResButton("Reset", variant: .danger)
                    }

                    // Permission Cards (S06)
                    PermissionPromptCardView(
                        title: "Local File Detection",
                        description: "Allow Apple Events to read sample rate metadata from local music files.",
                        state: .pending
                    )
                    PermissionPromptCardView(
                        title: "Automation Access",
                        description: "Granted for local lossless library metadata.",
                        state: .granted
                    )
                }
            }
        }
        .padding(DesignSpacing.s4)
        .background(RoundedRectangle(cornerRadius: DesignRadius.lg).fill(DesignColors.bg))
        .overlay(RoundedRectangle(cornerRadius: DesignRadius.lg).stroke(DesignColors.border, lineWidth: 1))
    }
}
