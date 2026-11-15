import AppKit
import SwiftUI
import Testing
@testable import HiResDesignSystem

@MainActor
struct DesignSystemTests {
    @Test("Color palettes define valid 6-digit hex strings")
    func palettesAreValidHex() {
        let palettes = [ColorPalette.light, ColorPalette.dark]
        for palette in palettes {
            let values = [
                palette.bg, palette.surface, palette.surfaceHover,
                palette.border, palette.borderInput, palette.text,
                palette.textMuted, palette.accent, palette.onAccent,
                palette.danger, palette.success, palette.warning
            ]
            for hex in values {
                #expect(hex.hasPrefix("#"))
                #expect(hex.count == 7)
            }
        }
    }

    @Test("Render isolated primitives gallery screenshot")
    func renderPrimitivesShowcase() throws {
        let view = DesignSystemShowcaseView()
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0

        guard let cgImage = renderer.cgImage else {
            Issue.record("Failed to render DesignSystemShowcaseView to CGImage")
            return
        }

        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            Issue.record("Failed to encode PNG data")
            return
        }

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("HiResSwitcher-Previews", isDirectory: true)
            .appendingPathComponent("primitives-preview.png")

        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try pngData.write(to: outputURL)
        #expect(FileManager.default.fileExists(atPath: outputURL.path))
    }
}
