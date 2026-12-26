import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settings: SettingsStore?
    private var engine: EyeRestTimerEngine?
    private var preBreakPillController: PreBreakPillController?
    private var breakOverlayController: BreakOverlayController?
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let settings = SettingsStore()
        let engine = EyeRestTimerEngine(settings: settings)
        let pillController = PreBreakPillController(engine: engine)
        let overlayController = BreakOverlayController(engine: engine)
        let statusController = StatusBarController(engine: engine, settings: settings)

        engine.onShowPreBreakPill = { [weak pillController] in
            pillController?.show()
        }
        engine.onHidePreBreakPill = { [weak pillController] in
            pillController?.hide()
        }
        engine.onShowBreakOverlay = { [weak statusController, weak overlayController] in
            statusController?.closePopover()
            overlayController?.show()
        }
        engine.onHideBreakOverlay = { [weak overlayController] in
            overlayController?.hide()
        }

        self.settings = settings
        self.engine = engine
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
