import AppKit
import HiResCore
import HiResDesignSystem
import SwiftUI

/// Manages the `NSStatusItem` (`S01`) and `NSPopover` (`S02`–`S06`) lifecycle.
@MainActor
public final class StatusBarController: NSObject, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private let viewModel: MenuViewModel

    public init(viewModel: MenuViewModel) {
        self.viewModel = viewModel
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        configurePopover()
        configureStatusButton()
        viewModel.onSnapshotUpdated = { [weak self] in
            self?.refreshStatusItemAppearance()
        }
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        let hostingController = NSHostingController(rootView: MenuPopoverRootView(viewModel: viewModel))
        popover.contentViewController = hostingController
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        refreshStatusItemAppearance()
    }

    public func refreshStatusItemAppearance() {
        guard let button = statusItem.button else { return }
        let variant = viewModel.statusBarBadgeVariant

        switch variant {
        case .iconOnly:
            button.image = NSImage(systemSymbolName: "waveform.path", accessibilityDescription: "HiRes Switcher")
            button.title = ""
            button.setAccessibilityLabel("HiRes Switcher")
        case .idle:
            button.image = NSImage(systemSymbolName: "waveform.path", accessibilityDescription: "HiRes Switcher")
            button.title = " -- kHz"
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.setAccessibilityLabel("HiRes Switcher, standby")
        case .rateOnly(let khzText):
            button.image = nil
            button.title = khzText
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.setAccessibilityLabel("HiRes Switcher, \(khzText)")
        case .rateAndBitDepth(let khzText, let bitDepthText, _):
            button.image = nil
            button.title = "\(khzText) · \(bitDepthText)"
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.setAccessibilityLabel("HiRes Switcher, \(khzText), \(bitDepthText)")
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            closePopover()
        } else {
            viewModel.navigate(to: .main)
            viewModel.isMenuOpen = true
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    public func closePopover() {
        popover.performClose(nil)
        viewModel.isMenuOpen = false
    }

    public func popoverDidClose(_ notification: Notification) {
        viewModel.isMenuOpen = false
        viewModel.navigate(to: .main)
    }
}
