import AppKit
import HiResCore
import HiResDesignSystem

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: SwitchCoordinator?
    private var viewModel: MenuViewModel?
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        do {
            let dbPath = DatabaseStore.defaultDatabasePath()
            let database = try DatabaseStore(path: dbPath)
            let hardware = CoreAudioEngine()
            let detector = AudioSourceDetector()
            let coordinator = SwitchCoordinator(
                hardware: hardware,
                detector: detector,
                database: database
            )

            let vm = MenuViewModel(
                coordinator: coordinator,
                onRequestQuit: { [weak self] in
                    self?.performCleanQuit()
                },
                onClosePopover: { [weak self] in
                    self?.statusBarController?.closePopover()
                }
            )
            self.coordinator = coordinator
            self.viewModel = vm
            self.statusBarController = StatusBarController(viewModel: vm)

            vm.bindStream()
            Task {
                await coordinator.start()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "HiRes Switcher Startup Error"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .critical
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel?.unbind()
        if let coordinator {
            let semaphore = DispatchSemaphore(value: 0)
            Task {
                await coordinator.shutdown()
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + 1.0)
        }
    }

    private func performCleanQuit() {
        statusBarController?.closePopover()
        NSApp.terminate(nil)
    }
}

@main
enum HiResSwitcherMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
