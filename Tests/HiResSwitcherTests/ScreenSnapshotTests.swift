import AppKit
import Foundation
import HiResCore
import HiResDesignSystem
import SwiftUI
import Testing
@testable import HiResSwitcher

@MainActor
struct ScreenSnapshotTests {
    private static func makeDevices() -> [AudioOutputDevice] {
        [
            AudioOutputDevice(
                deviceUID: "usb-dac-pro",
                coreAudioID: 10,
                name: "Precision Reference USB-C Balanced Studio Audio Interface Pro 60Ch",
                transportType: .usb,
                isSystemDefault: true,
                isConnected: true,
                currentSampleRateHz: 192_000,
                currentBitDepth: 24,
                supportedFormats: [
                    SupportedAudioFormat(sampleRateHz: 44_100, bitDepth: 16),
                    SupportedAudioFormat(sampleRateHz: 96_000, bitDepth: 24),
                    SupportedAudioFormat(sampleRateHz: 192_000, bitDepth: 24)
                ]
            ),
            AudioOutputDevice(
                deviceUID: "built-in",
                coreAudioID: 11,
                name: "Mac Studio Speakers",
                transportType: .builtIn,
                isSystemDefault: false,
                isConnected: true,
                currentSampleRateHz: 48_000,
                currentBitDepth: 24,
                supportedFormats: [
                    SupportedAudioFormat(sampleRateHz: 44_100, bitDepth: 24),
                    SupportedAudioFormat(sampleRateHz: 48_000, bitDepth: 24)
                ]
            )
        ]
    }

    @Test("MenuViewModel formats status bar variants and keyboard navigation")
    func viewModelDisplayVariantsAndNavigation() {
        let devices = Self.makeDevices()
        let vm = MenuViewModel(
            initialSnapshot: AppStatusSnapshot(
                latestSampleRateHz: 192_000,
                latestBitDepth: 24,
                activeDevice: devices[0],
                availableDevices: devices,
                preferences: AppPreferences(showSampleRateInMenuBar: true, bitDepthSwitchingEnabled: true)
            )
        )
        #expect(vm.statusBarBadgeVariant == .rateAndBitDepth(khzText: "192.0 kHz", bitDepthText: "24-bit", isWarning: false))
        vm.moveHighlight(delta: 1, itemCount: MainMenuScreenView.itemCount)
        #expect(vm.highlightedIndex == 0)
        vm.moveHighlight(delta: -1, itemCount: MainMenuScreenView.itemCount)
        #expect(vm.highlightedIndex == MainMenuScreenView.itemCount - 1)
        vm.navigate(to: .outputDevices)
        #expect(vm.route == .outputDevices)
        vm.navigate(to: .rateControl)
        #expect(vm.route == .rateControl)
        vm.navigate(to: .history)
        #expect(vm.route == .history)
        vm.navigateBack()
        #expect(vm.route == .main)
        #expect(MenuViewModel.loadBrandIconImage() != nil)
    }

    @Test("Render UI preview snapshots S01 through S08")
    func renderAllScreens() throws {
        let devices = Self.makeDevices()
        let outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HiResSwitcher-Previews", isDirectory: true)
            .appendingPathComponent("screens", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        // S01: Status Bar Badges across states (icon, rate, rate+bitdepth, idle)
        let s01View = VStack(alignment: .leading, spacing: DesignSpacing.s3) {
            HStack(spacing: DesignSpacing.s2) {
                MenuBarStatusBadge(variant: .iconOnly)
                MenuBarStatusBadge(variant: .rateOnly(khzText: "192.0 kHz"), isMenuOpen: true)
                MenuBarStatusBadge(variant: .rateAndBitDepth(khzText: "96.0 kHz", bitDepthText: "24-bit", isWarning: false))
                MenuBarStatusBadge(variant: .idle)
            }
            .padding(DesignSpacing.s2)
            .background(RoundedRectangle(cornerRadius: DesignRadius.md).fill(DesignColors.surface))
        }
        .padding(DesignSpacing.s4)
        .background(DesignColors.bg)
        .environment(\.colorScheme, .dark)
        try savePNG(view: s01View, to: outputDir.appendingPathComponent("S01.png"))

        // S02: Main Menu across Active, Idle, and Error states
        let activeVM = MenuViewModel(
            initialSnapshot: AppStatusSnapshot(
                latestSampleRateHz: 192_000,
                latestBitDepth: 24,
                activeDevice: AudioOutputDevice(
                    deviceUID: "pma-50",
                    coreAudioID: 1,
                    name: "USB Reference DAC",
                    transportType: .usb,
                    isSystemDefault: true,
                    currentSampleRateHz: 192_000,
                    currentBitDepth: 24,
                    supportedFormats: []
                ),
                availableDevices: devices,
                preferences: AppPreferences(showSampleRateInMenuBar: true, bitDepthSwitchingEnabled: true)
            )
        )
        let idleVM = MenuViewModel(
            initialSnapshot: AppStatusSnapshot(
                latestSampleRateHz: -1,
                activeDevice: devices[1],
                availableDevices: devices,
                preferences: AppPreferences()
            )
        )
        let errorVM = MenuViewModel(
            initialSnapshot: AppStatusSnapshot(
                latestSampleRateHz: -1,
                activeDevice: nil,
                availableDevices: [],
                preferences: AppPreferences(),
                deviceErrorMessage: "No Output Device"
            )
        )
        let s02View = HStack(alignment: .top, spacing: DesignSpacing.s4) {
            MainMenuScreenView(viewModel: activeVM).environment(\.colorScheme, .dark)
            MainMenuScreenView(viewModel: idleVM).environment(\.colorScheme, .light)
            MainMenuScreenView(viewModel: errorVM).environment(\.colorScheme, .dark)
        }
        .padding(DesignSpacing.s4)
        .background(Color(nsColor: .windowBackgroundColor))
        try savePNG(view: s02View, to: outputDir.appendingPathComponent("S02.png"))

        // S03: Output Devices (long 60-char name + pinned offline fallback)
        let disconnectedDevices = devices + [
            AudioOutputDevice(
                deviceUID: "missing-dac",
                coreAudioID: 0,
                name: "Saved Portable DAC",
                transportType: .usb,
                isSystemDefault: false,
                isConnected: false,
                currentSampleRateHz: 44_100,
                supportedFormats: []
            )
        ]
        let s03VM = MenuViewModel(
            initialSnapshot: AppStatusSnapshot(
                latestSampleRateHz: 192_000,
                activeDevice: devices[0],
                availableDevices: disconnectedDevices,
                preferences: AppPreferences(selectedDeviceUID: "usb-dac-pro")
            )
        )
        try savePNG(
            view: OutputDevicesScreenView(viewModel: s03VM).padding(DesignSpacing.s3).environment(\.colorScheme, .dark),
            to: outputDir.appendingPathComponent("S03.png")
        )

        // S04: Automation Script (configured + error)
        let s04ConfiguredVM = MenuViewModel(
            initialSnapshot: AppStatusSnapshot(
                preferences: AppPreferences(selectedScriptPath: "/Users/audio/Scripts/on-rate-change.sh")
            )
        )
        let s04ErrorVM = MenuViewModel(
            initialSnapshot: AppStatusSnapshot(
                preferences: AppPreferences(selectedScriptPath: "/Users/audio/Scripts/bad.sh"),
                scriptErrorMessage: "Permission denied (+x missing)"
            )
        )
        let s04View = HStack(alignment: .top, spacing: DesignSpacing.s3) {
            ScriptingScreenView(viewModel: s04ConfiguredVM).environment(\.colorScheme, .dark)
            ScriptingScreenView(viewModel: s04ErrorVM).environment(\.colorScheme, .light)
        }
        .padding(DesignSpacing.s3)
        try savePNG(view: s04View, to: outputDir.appendingPathComponent("S04.png"))

        // S05: About Screen
        let s05VM = MenuViewModel()
        try savePNG(
            view: AboutScreenView(viewModel: s05VM).padding(DesignSpacing.s3).environment(\.colorScheme, .dark),
            to: outputDir.appendingPathComponent("S05.png")
        )

        // S06: Permissions & Login Setup (pending + denied)
        let s06Pending = MenuViewModel(
            initialSnapshot: AppStatusSnapshot(automationPermission: .pending)
        )
        let s06Denied = MenuViewModel(
            initialSnapshot: AppStatusSnapshot(
                preferences: AppPreferences(launchAtLogin: true),
                automationPermission: .denied
            )
        )
        let s06View = HStack(alignment: .top, spacing: DesignSpacing.s3) {
            PermissionsScreenView(viewModel: s06Pending).environment(\.colorScheme, .light)
            PermissionsScreenView(viewModel: s06Denied).environment(\.colorScheme, .dark)
        }
        .padding(DesignSpacing.s3)
        try savePNG(view: s06View, to: outputDir.appendingPathComponent("S06.png"))

        // S07: Sample Rate & Cap Control
        let s07VM = MenuViewModel(
            initialSnapshot: AppStatusSnapshot(
                latestSampleRateHz: 96_000,
                latestBitDepth: 24,
                activeDevice: devices[0],
                availableDevices: devices,
                preferences: AppPreferences(maxSampleRateHz: 96_000)
            )
        )
        try savePNG(
            view: RateControlScreenView(viewModel: s07VM).padding(DesignSpacing.s3).environment(\.colorScheme, .dark),
            to: outputDir.appendingPathComponent("S07.png")
        )

        // S08: Recent Switch History
        let s08VM = MenuViewModel(
            initialSnapshot: AppStatusSnapshot(
                latestSampleRateHz: 96_000,
                latestBitDepth: 24,
                activeDevice: devices[0],
                availableDevices: devices,
                recentSwitches: [
                    SwitchHistoryItem(
                        id: "h1",
                        createdAt: "2026-11-15T19:21:10.000Z",
                        sourceApp: "afplay",
                        trackTitle: "afplay::96.0 kHz",
                        deviceName: "Cayin RU3 (U2)",
                        previousRateHz: 44_100,
                        requestedRateHz: 96_000,
                        appliedRateHz: 96_000,
                        appliedBitDepth: 24,
                        strategy: .exact,
                        status: .applied,
                        durationMs: 42
                    )
                ]
            )
        )
        try savePNG(
            view: SwitchHistoryScreenView(viewModel: s08VM).padding(DesignSpacing.s3).environment(\.colorScheme, .dark),
            to: outputDir.appendingPathComponent("S08.png")
        )
    }

    private func savePNG<V: View>(view: V, to url: URL) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        guard let cgImage = renderer.cgImage else {
            Issue.record("Failed to render \(url.lastPathComponent)")
            return
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            Issue.record("Failed to encode PNG for \(url.lastPathComponent)")
            return
        }
        try data.write(to: url)
    }

    @Test("BUG-004 / F03-E3: OutputDevicesScreenView constrains vertical height for 16+ devices")
    func outputDevicesScreenConstrainsHeight() {
        var manyDevices: [AudioOutputDevice] = []
        for index in 1...16 {
            let transport: AudioTransportType = index % 2 == 0 ? .virtual : .usb
            manyDevices.append(
                AudioOutputDevice(
                    deviceUID: "virtual-\(index)",
                    coreAudioID: UInt32(200 + index),
                    name: "🎧 Virtual DAC Channel \(index) Pro",
                    transportType: transport,
                    isSystemDefault: index == 1,
                    isConnected: true,
                    currentSampleRateHz: 96_000,
                    currentBitDepth: 24,
                    supportedFormats: [SupportedAudioFormat(sampleRateHz: 96_000, bitDepth: 24)]
                )
            )
        }
        let vm = MenuViewModel(
            initialSnapshot: AppStatusSnapshot(
                latestSampleRateHz: 96_000,
                latestBitDepth: 24,
                activeDevice: manyDevices[0],
                availableDevices: manyDevices
            )
        )
        let hosting = NSHostingView(
            rootView: OutputDevicesScreenView(viewModel: vm)
                .environment(\.colorScheme, .dark)
        )
        let size = hosting.fittingSize
        #expect(size.width <= DesignLayout.popoverMaxWidth)
        #expect(size.height <= 360)
    }

    @Test("F01-E1 / F02-H1 / F06-N1: Idle state, ? bits unknown depth, and TCC denied status card")
    func statusBarUnknownBitDepthAndPermissionsStates() {
        let idleVM = MenuViewModel(
            initialSnapshot: AppStatusSnapshot(
                latestSampleRateHz: -1,
                latestBitDepth: nil,
                activeDevice: nil,
                availableDevices: [],
                preferences: AppPreferences(showSampleRateInMenuBar: true, bitDepthSwitchingEnabled: false),
                automationPermission: .denied
            )
        )
        #expect(idleVM.statusBarBadgeVariant == .idle)
        #expect(idleVM.headerDeviceSubtitle == "No Output Device")
        #expect(idleVM.headerStatusKind == .missingDevice)

        let unknownDepthVM = MenuViewModel(
            initialSnapshot: AppStatusSnapshot(
                latestSampleRateHz: 96_000,
                latestBitDepth: nil,
                activeDevice: Self.makeDevices()[0],
                availableDevices: Self.makeDevices(),
                preferences: AppPreferences(showSampleRateInMenuBar: true, bitDepthSwitchingEnabled: true)
            )
        )
        #expect(unknownDepthVM.statusBarBadgeVariant == .rateAndBitDepth(khzText: "96.0 kHz", bitDepthText: "? bits", isWarning: true))
    }
}
