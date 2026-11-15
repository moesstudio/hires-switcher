import SwiftUI

/// Display modes for the macOS menu bar status item (`S01`).
public enum MenuBarBadgeVariant: Sendable, Equatable {
    case iconOnly
    case rateOnly(khzText: String)
    case rateAndBitDepth(khzText: String, bitDepthText: String, isWarning: Bool)
    case idle
}

/// Status bar item preview & component (`S01`).
public struct MenuBarStatusBadge: View {
    public let variant: MenuBarBadgeVariant
    public let isMenuOpen: Bool

    public init(variant: MenuBarBadgeVariant, isMenuOpen: Bool = false) {
        self.variant = variant
        self.isMenuOpen = isMenuOpen
    }

    public var body: some View {
        HStack(spacing: DesignSpacing.s1) {
            switch variant {
            case .iconOnly:
                Image(systemName: "waveform.path")
                    .font(DesignTypography.xs)
                    .foregroundStyle(DesignColors.text)
            case .idle:
                Image(systemName: "waveform.path")
                    .font(DesignTypography.xs)
                    .foregroundStyle(DesignColors.textMuted)
                Text("-- kHz")
                    .font(DesignTypography.xs)
                    .monospacedDigit()
                    .foregroundStyle(DesignColors.textMuted)
            case .rateOnly(let khzText):
                Text(khzText)
                    .font(DesignTypography.xs)
                    .monospacedDigit()
                    .foregroundStyle(DesignColors.text)
            case .rateAndBitDepth(let khzText, let bitDepthText, let isWarning):
                Text("\(khzText) · \(bitDepthText)")
                    .font(DesignTypography.xs)
                    .monospacedDigit()
                    .foregroundStyle(isWarning ? DesignColors.warning : DesignColors.text)
            }
        }
        .frame(height: DesignLayout.statusBarHeight)
        .padding(.horizontal, DesignSpacing.s2)
        .background(
            RoundedRectangle(cornerRadius: DesignRadius.sm)
                .fill(isMenuOpen ? DesignColors.surfaceHover : Color.clear)
        )
        .accessibilityElement(children: .combine)
    }
}

/// Container surface for menu dropdown and extended popovers (`S02`–`S05`).
public struct MenuContainer<Content: View>: View {
    public let width: CGFloat
    @ViewBuilder public let content: () -> Content

    public init(width: CGFloat = DesignLayout.menuWidth, @ViewBuilder content: @escaping () -> Content) {
        self.width = width
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: DesignSpacing.s1) {
            content()
        }
        .padding(.horizontal, DesignLayout.paddingMenuHorizontal)
        .padding(.vertical, DesignLayout.paddingMenuVertical)
        .frame(width: width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DesignRadius.lg)
                .fill(DesignColors.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignRadius.lg)
                .stroke(DesignColors.border, lineWidth: DesignLayout.borderWidth)
        )
    }
}

/// Prominent sample rate and active DAC device header (`S02`).
public struct RateDeviceHeaderView: View {
    public enum StatusKind: Sendable, Equatable {
        case matched
        case fallbackWarning
        case idle
        case missingDevice
    }

    public let rateText: String
    public let bitDepthText: String?
    public let deviceName: String
    public let statusKind: StatusKind

    public init(
        rateText: String,
        bitDepthText: String? = nil,
        deviceName: String,
        statusKind: StatusKind = .matched
    ) {
        self.rateText = rateText
        self.bitDepthText = bitDepthText
        self.deviceName = deviceName
        self.statusKind = statusKind
    }

    public var body: some View {
        VStack(spacing: DesignSpacing.s1) {
            Text(rateText)
                .font(DesignTypography.xl)
                .monospacedDigit()
                .foregroundStyle(statusKind == .missingDevice ? DesignColors.danger : DesignColors.text)

            HStack(spacing: DesignSpacing.s1) {
                Text(deviceName)
                    .font(DesignTypography.sm)
                    .foregroundStyle(DesignColors.textMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let bitDepthText {
                    Text(bitDepthText)
                        .font(DesignTypography.xs)
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, DesignSpacing.s1)
                        .padding(.vertical, DesignLayout.badgePaddingVertical)
                        .background(
                            Capsule()
                                .fill(DesignColors.bg)
                        )
                        .overlay(
                            Capsule()
                                .stroke(DesignColors.border, lineWidth: DesignLayout.borderWidth)
                        )
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DesignSpacing.s2)
        .padding(.horizontal, DesignSpacing.s3)
        .accessibilityElement(children: .combine)
    }

    private var badgeColor: Color {
        switch statusKind {
        case .matched:
            return DesignColors.success
        case .fallbackWarning:
            return DesignColors.warning
        case .idle:
            return DesignColors.textMuted
        case .missingDevice:
            return DesignColors.danger
        }
    }
}

/// Standard menu divider respecting theme border token.
public struct MenuDivider: View {
    public init() {}

    public var body: some View {
        Rectangle()
            .fill(DesignColors.border)
            .frame(height: DesignLayout.borderWidth)
            .padding(.horizontal, DesignSpacing.s2)
            .padding(.vertical, DesignSpacing.s1)
    }
}

/// Shared hoverable row container enforcing uniform height, padding, and gutter spacing.
private struct MenuRowButton<Content: View>: View {
    let isDisabled: Bool
    let isHighlighted: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Content
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DesignSpacing.s2) {
                label()
            }
            .padding(.horizontal, DesignSpacing.s2)
            .frame(height: DesignLayout.menuRowHeight)
            .background(
                RoundedRectangle(cornerRadius: DesignRadius.sm)
                    .fill((isHighlighted || (isHovered && !isDisabled)) ? DesignColors.surfaceHover : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

/// Toggleable menu item row with checkmark indicator (`S02`).
public struct MenuToggleRowView: View {
    public let title: String
    public let isChecked: Bool
    public let isDisabled: Bool
    public let isHighlighted: Bool
    public let action: () -> Void

    public init(
        title: String,
        isChecked: Bool,
        isDisabled: Bool = false,
        isHighlighted: Bool = false,
        action: @escaping () -> Void = {}
    ) {
        self.title = title
        self.isChecked = isChecked
        self.isDisabled = isDisabled
        self.isHighlighted = isHighlighted
        self.action = action
    }

    public var body: some View {
        MenuRowButton(isDisabled: isDisabled, isHighlighted: isHighlighted, action: action) {
            Image(systemName: "checkmark")
                .font(DesignTypography.xs)
                .foregroundStyle(DesignColors.accent)
                .opacity(isChecked ? 1 : 0)
                .frame(width: DesignLayout.checkmarkGutter)

            Text(title)
                .font(DesignTypography.sm)
                .foregroundStyle(isDisabled ? DesignColors.textMuted : DesignColors.text)
            Spacer()
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isChecked ? "On" : "Off")
    }
}

/// Submenu trigger row with right chevron (`S02` -> `S03`, `S04`, `S05`).
public struct SubmenuParentRowView: View {
    public let title: String
    public let isHighlighted: Bool
    public let action: () -> Void

    public init(title: String, isHighlighted: Bool = false, action: @escaping () -> Void = {}) {
        self.title = title
        self.isHighlighted = isHighlighted
        self.action = action
    }

    public var body: some View {
        MenuRowButton(isDisabled: false, isHighlighted: isHighlighted, action: action) {
            Spacer().frame(width: DesignLayout.checkmarkGutter)
            Text(title)
                .font(DesignTypography.sm)
                .foregroundStyle(DesignColors.text)
            Spacer()
            Image(systemName: "chevron.right")
                .font(DesignTypography.xs)
                .foregroundStyle(DesignColors.textMuted)
        }
    }
}

/// CoreAudio output device selection row (`S03`).
public struct DeviceRadioRowView: View {
    public let name: String
    public let transportLabel: String
    public let isSelected: Bool
    public let isConnected: Bool
    public let isHighlighted: Bool
    public let action: () -> Void

    public init(
        name: String,
        transportLabel: String,
        isSelected: Bool,
        isConnected: Bool = true,
        isHighlighted: Bool = false,
        action: @escaping () -> Void = {}
    ) {
        self.name = name
        self.transportLabel = transportLabel
        self.isSelected = isSelected
        self.isConnected = isConnected
        self.isHighlighted = isHighlighted
        self.action = action
    }

    public var body: some View {
        MenuRowButton(isDisabled: false, isHighlighted: isHighlighted, action: action) {
            Image(systemName: "checkmark")
                .font(DesignTypography.xs)
                .foregroundStyle(DesignColors.accent)
                .opacity(isSelected ? 1 : 0)
                .frame(width: DesignLayout.checkmarkGutter)

            Text(name)
                .font(DesignTypography.sm)
                .foregroundStyle(isConnected ? DesignColors.text : DesignColors.textMuted)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer()

            Text(isConnected ? transportLabel : "Offline")
                .font(DesignTypography.xs)
                .foregroundStyle(isConnected ? DesignColors.textMuted : DesignColors.warning)
        }
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
    }
}

/// Non-interactive script path label (`S04`).
public struct MutedPathReadoutView: View {
    public let pathText: String
    public let isError: Bool

    public init(pathText: String, isError: Bool = false) {
        self.pathText = pathText
        self.isError = isError
    }

    public var body: some View {
        Text(pathText)
            .font(isError ? DesignTypography.xs : DesignTypography.xsMono)
            .foregroundStyle(isError ? DesignColors.danger : DesignColors.textMuted)
            .lineLimit(1)
            .truncationMode(isError ? .tail : .middle)
            .padding(.horizontal, DesignSpacing.s2)
            .padding(.vertical, DesignSpacing.s1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Full-width menu action row aligned to the standard menu checkmark gutter (`S02`, `S04`, `S05`).
public struct ActionMenuRowView: View {
    public let title: String
    public let isDestructive: Bool
    public let isDisabled: Bool
    public let isHighlighted: Bool
    public let action: () -> Void

    public init(
        _ title: String,
        isDestructive: Bool = false,
        isDisabled: Bool = false,
        isHighlighted: Bool = false,
        action: @escaping () -> Void = {}
    ) {
        self.title = title
        self.isDestructive = isDestructive
        self.isDisabled = isDisabled
        self.isHighlighted = isHighlighted
        self.action = action
    }

    public var body: some View {
        MenuRowButton(isDisabled: isDisabled, isHighlighted: isHighlighted, action: action) {
            Spacer().frame(width: DesignLayout.checkmarkGutter)
            Text(title)
                .font(DesignTypography.sm)
                .foregroundStyle(foreground)
            Spacer()
        }
    }

    private var foreground: Color {
        if isDisabled {
            return DesignColors.textMuted
        }
        return isDestructive ? DesignColors.danger : DesignColors.text
    }
}

/// Semantic button supporting primary, secondary, ghost, and danger variants (`S02`, `S04`, `S06`).
public struct HiResButton: View {
    public enum Variant: Sendable {
        case primary
        case secondary
        case ghost
        case danger
    }

    public let title: String
    public let variant: Variant
    public let isLoading: Bool
    public let isDisabled: Bool
    public let action: () -> Void

    public init(
        _ title: String,
        variant: Variant = .primary,
        isLoading: Bool = false,
        isDisabled: Bool = false,
        action: @escaping () -> Void = {}
    ) {
        self.title = title
        self.variant = variant
        self.isLoading = isLoading
        self.isDisabled = isDisabled
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: DesignSpacing.s2) {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(title)
                    .font(DesignTypography.smMedium)
            }
            .padding(.horizontal, DesignSpacing.s3)
            .frame(height: DesignLayout.buttonHeight)
            .foregroundStyle(foreground)
            .background(
                RoundedRectangle(cornerRadius: DesignRadius.md)
                    .fill(background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DesignRadius.md)
                    .stroke(borderColor, lineWidth: variant == .secondary ? DesignLayout.borderWidth : DesignSpacing.s0)
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled || isLoading)
        .opacity(isDisabled ? 0.55 : 1.0)
    }

    private var foreground: Color {
        switch variant {
        case .primary:
            return DesignColors.onAccent
        case .secondary, .ghost:
            return DesignColors.text
        case .danger:
            return DesignColors.danger
        }
    }

    private var background: Color {
        switch variant {
        case .primary:
            return DesignColors.accent
        case .secondary:
            return DesignColors.surface
        case .ghost, .danger:
            return Color.clear
        }
    }

    private var borderColor: Color {
        switch variant {
        case .secondary:
            return DesignColors.borderInput
        case .primary, .ghost, .danger:
            return Color.clear
        }
    }
}

/// Guided permissions and setup status card (`S06`).
public struct PermissionPromptCardView: View {
    public enum PermissionState: Sendable {
        case pending
        case granted
        case denied
    }

    public let title: String
    public let description: String
    public let state: PermissionState
    public let width: CGFloat?
    public let onPrimaryAction: () -> Void
    public let onSecondaryAction: () -> Void

    public init(
        title: String,
        description: String,
        state: PermissionState,
        width: CGFloat? = DesignLayout.cardWidth,
        onPrimaryAction: @escaping () -> Void = {},
        onSecondaryAction: @escaping () -> Void = {}
    ) {
        self.title = title
        self.description = description
        self.state = state
        self.width = width
        self.onPrimaryAction = onPrimaryAction
        self.onSecondaryAction = onSecondaryAction
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: DesignSpacing.s3) {
            HStack(spacing: DesignSpacing.s2) {
                Image(systemName: statusIcon)
                    .foregroundStyle(statusColor)
                Text(title)
                    .font(DesignTypography.lg)
                    .foregroundStyle(DesignColors.text)
                Spacer()
                Text(statusLabel)
                    .font(DesignTypography.xs)
                    .foregroundStyle(statusColor)
            }

            Text(description)
                .font(DesignTypography.sm)
                .foregroundStyle(DesignColors.textMuted)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: DesignSpacing.s2) {
                if state == .pending {
                    HiResButton("Allow Access", variant: .primary, action: onPrimaryAction)
                    HiResButton("Later", variant: .secondary, action: onSecondaryAction)
                } else if state == .denied {
                    HiResButton("Open System Settings", variant: .secondary, action: onPrimaryAction)
                }
            }
        }
        .padding(DesignSpacing.s4)
        .frame(width: width, alignment: .leading)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DesignRadius.lg)
                .fill(DesignColors.bg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignRadius.lg)
                .stroke(DesignColors.border, lineWidth: DesignLayout.borderWidth)
        )
    }

    private var statusIcon: String {
        switch state {
        case .pending:
            return "lock.shield"
        case .granted:
            return "checkmark.seal.fill"
        case .denied:
            return "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch state {
        case .pending:
            return DesignColors.accent
        case .granted:
            return DesignColors.success
        case .denied:
            return DesignColors.warning
        }
    }

    private var statusLabel: String {
        switch state {
        case .pending:
            return "Required"
        case .granted:
            return "Granted"
        case .denied:
            return "Blocked"
        }
    }
}
