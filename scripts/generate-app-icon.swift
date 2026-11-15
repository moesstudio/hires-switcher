import AppKit
import SwiftUI

let rootDir = CommandManager.rootDir()
let inputURL = URL(fileURLWithPath: rootDir).appendingPathComponent("Icon HiRes Switcher.jpeg")
let resourcesDir = URL(fileURLWithPath: rootDir).appendingPathComponent("Sources/HiResSwitcher/Resources", isDirectory: true)
let scratchDir = URL(fileURLWithPath: rootDir).appendingPathComponent(".build/AppIcon.iconset", isDirectory: true)

enum CommandManager {
    static func rootDir() -> String {
        let cwd = FileManager.default.currentDirectoryPath
        if FileManager.default.fileExists(atPath: "\(cwd)/Package.swift") {
            return cwd
        }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().path
    }
}

guard let sourceImage = NSImage(contentsOf: inputURL) else {
    fputs("Failed to load \(inputURL.path)\n", stderr)
    exit(1)
}

@MainActor
func renderMasterIcon() -> NSImage {
    let view = ZStack {
        Image(nsImage: sourceImage)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fill)
            .frame(width: 824, height: 824)
            .clipShape(RoundedRectangle(cornerRadius: 185, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 185, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.28), lineWidth: 2)
            )
            .shadow(color: .black.opacity(0.32), radius: 18, x: 0, y: 12)
    }
    .frame(width: 1024, height: 1024)
    .background(Color.clear)

    let renderer = ImageRenderer(content: view)
    renderer.scale = 1.0
    renderer.proposedSize = ProposedViewSize(width: 1024, height: 1024)
    guard let cgImage = renderer.cgImage else {
        fputs("ImageRenderer failed\n", stderr)
        exit(1)
    }
    return NSImage(cgImage: cgImage, size: NSSize(width: 1024, height: 1024))
}

func savePNG(_ image: NSImage, pixelSize: Int, to url: URL) throws {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "IconGen", code: 1)
    }
    rep.size = NSSize(width: pixelSize, height: pixelSize)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize),
               from: NSRect(origin: .zero, size: image.size),
               operation: .copy,
               fraction: 1.0)
    NSGraphicsContext.restoreGraphicsState()
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 2)
    }
    try data.write(to: url)
}

@MainActor
func main() throws {
    let _ = NSApplication.shared
    let master = renderMasterIcon()

    try FileManager.default.removeItem(at: scratchDir)
    try? FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

    let specs: [(String, Int)] = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024),
    ]
    for (filename, px) in specs {
        try savePNG(master, pixelSize: px, to: scratchDir.appendingPathComponent(filename))
    }

    // Export preview image bundled for About screen
    try savePNG(master, pixelSize: 256, to: resourcesDir.appendingPathComponent("AppIconPreview.png"))
    print("Iconset prepared at \(scratchDir.path)")
}

MainActor.assumeIsolated {
    try! main()
}
