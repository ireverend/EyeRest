import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settings: SettingsStore?
    private var timerManager: TimerManager?
    private var preBreakPillController: PreBreakPillController?
    private var breakOverlayController: BreakOverlayController?
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let settings = SettingsStore()
        let timerManager = TimerManager(settings: settings)
        let pillController = PreBreakPillController(timerManager: timerManager)
        let overlayController = BreakOverlayController(timerManager: timerManager)
        let statusController = StatusBarController(timerManager: timerManager, settings: settings)

        timerManager.onShowPreBreakPill = { [weak pillController] in
            pillController?.show()
        }
        timerManager.onHidePreBreakPill = { [weak pillController] in
            pillController?.hide()
        }
        timerManager.onShowBreakOverlay = { [weak statusController, weak overlayController] in
            statusController?.closePopover()
            overlayController?.show()
        }
        timerManager.onHideBreakOverlay = { [weak overlayController] in
            overlayController?.hide()
        }

        self.settings = settings
        self.timerManager = timerManager
        self.preBreakPillController = pillController
        self.breakOverlayController = overlayController
        self.statusBarController = statusController
    }
}

@main
struct EyeRestMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
