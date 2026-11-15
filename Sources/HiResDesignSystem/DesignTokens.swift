import AppKit
import SwiftUI

/// Semantic color role palette for HiRes Switcher.
public struct ColorPalette: Sendable {
    public let bg: String
    public let surface: String
    public let surfaceHover: String
    public let border: String
    public let borderInput: String
    public let text: String
    public let textMuted: String
    public let accent: String
    public let onAccent: String
    public let danger: String
    public let success: String
    public let warning: String

    /// Light appearance palette.
    public static let light = ColorPalette(
        bg: "#ffffff",
        surface: "#f3f4f6",
        surfaceHover: "#e5e7eb",
        border: "#d0d5dd",
        borderInput: "#667085",
        text: "#111827",
        textMuted: "#4b5563",
        accent: "#7522ba",
        onAccent: "#ffffff",
        danger: "#b42318",
        success: "#067647",
        warning: "#9a4d00"
    )

    /// Dark appearance palette.
    public static let dark = ColorPalette(
        bg: "#1c1d21",
        surface: "#26282e",
        surfaceHover: "#33363f",
        border: "#3e424d",
        borderInput: "#8b92a1",
        text: "#f3f4f6",
        textMuted: "#adb5c2",
        accent: "#c792ff",
        onAccent: "#1a0b2e",
        danger: "#ff8a80",
        success: "#4ade80",
        warning: "#fbbf24"
    )
}

/// Semantic adaptive color tokens for SwiftUI and AppKit views.
public enum DesignColors {
    public static let bg = adaptiveColor(\.bg)
    public static let surface = adaptiveColor(\.surface)
    public static let surfaceHover = adaptiveColor(\.surfaceHover)
    public static let border = adaptiveColor(\.border)
    public static let borderInput = adaptiveColor(\.borderInput)
    public static let text = adaptiveColor(\.text)
    public static let textMuted = adaptiveColor(\.textMuted)
    public static let accent = adaptiveColor(\.accent)
    public static let onAccent = adaptiveColor(\.onAccent)
    public static let danger = adaptiveColor(\.danger)
    public static let success = adaptiveColor(\.success)
    public static let warning = adaptiveColor(\.warning)

    private static func adaptiveColor(_ keyPath: KeyPath<ColorPalette, String> & Sendable) -> Color {
        let lightColor = nsColor(hex: ColorPalette.light[keyPath: keyPath])
        let darkColor = nsColor(hex: ColorPalette.dark[keyPath: keyPath])
        let dynamic = NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? darkColor : lightColor
        }
        return Color(nsColor: dynamic)
    }

    /// Parses a 6-digit RGB hex string into an sRGB `NSColor`.
    public static func nsColor(hex: String) -> NSColor {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return .magenta
        }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }
}

/// Typography scale for HiRes Switcher UI views.
public enum DesignTypography {
    public static let xs = Font.system(size: 12, weight: .medium)
    public static let xsMono = Font.system(size: 12, weight: .medium, design: .monospaced)
    public static let sm = Font.system(size: 13, weight: .regular)
    public static let smMedium = Font.system(size: 13, weight: .medium)
    public static let base = Font.system(size: 15, weight: .regular)
    public static let lg = Font.system(size: 18, weight: .semibold)
    public static let xl = Font.system(size: 26, weight: .bold)
    public static let display = Font.system(size: 34, weight: .bold)
}

/// 4px/8px spacing scale.
public enum DesignSpacing {
    public static let s0: CGFloat = 0
    public static let s1: CGFloat = 4
    public static let s2: CGFloat = 8
    public static let s3: CGFloat = 12
    public static let s4: CGFloat = 16
    public static let s5: CGFloat = 24
    public static let s6: CGFloat = 32
    public static let s7: CGFloat = 48
    public static let s8: CGFloat = 64
}

/// Corner radius scale.
public enum DesignRadius {
    public static let sm: CGFloat = 5
    public static let md: CGFloat = 8
    public static let lg: CGFloat = 12
    public static let pill: CGFloat = 999
}

/// Popover and menu layout metrics.
public enum DesignLayout {
    public static let menuWidth: CGFloat = 256
    public static let popoverMaxWidth: CGFloat = 340
    public static let cardWidth: CGFloat = 312
    public static let menuRowHeight: CGFloat = 26
    public static let buttonHeight: CGFloat = 30
    public static let statusBarHeight: CGFloat = 24
    public static let checkmarkGutter: CGFloat = 14
    public static let borderWidth: CGFloat = 1
    public static let badgePaddingVertical: CGFloat = 1
    public static let paddingMenuHorizontal: CGFloat = 6
    public static let paddingMenuVertical: CGFloat = 6
    public static let maxDeviceListHeight: CGFloat = 240
    public static let maxInlineDeviceRows: Int = 8
}
