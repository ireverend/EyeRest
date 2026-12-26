import AppKit
import Combine
import SwiftUI

@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let engine: EyeRestTimerEngine
    private let settings: SettingsStore
    private let popoverUIState = PopoverUIState()
    private let statusItem: NSStatusItem
    private let popover: NSPopover

    private var cancellables = Set<AnyCancellable>()
    private var lastRenderedSymbol: String?
    private var lastRenderedTitle: String?
    private var lastRenderedIconOnly: Bool?
    private var outsideClickMonitor: Any?

    init(engine: EyeRestTimerEngine, settings: SettingsStore) {
        self.engine = engine
        self.settings = settings
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        configureStatusButton()
        configurePopover()
        bindUpdates()
        updateStatusItemAppearance()
    }

    func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
        removeOutsideClickMonitor()
    }

    // MARK: - Setup

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        let rootView = PopoverView(
            engine: engine,
            settings: settings,
            uiState: popoverUIState,
            onTakeBreakNow: { [weak self] in
                self?.closePopover()
                self?.engine.takeBreakNow()
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )
        let hostingController = NSHostingController(rootView: rootView)
        popover.contentViewController = hostingController
    }

    private func bindUpdates() {
        Publishers.CombineLatest4(
            engine.$state,
            engine.$remainingSeconds,
            engine.$breakRemainingSeconds,
            settings.$showTimeInMenuBar
        )
        .sink { [weak self] state, remainingSeconds, breakRemainingSeconds, showTimeInMenuBar in
            self?.updateStatusItemAppearance(
                state: state,
                remainingSeconds: remainingSeconds,
                breakRemainingSeconds: breakRemainingSeconds,
                showTimeInMenuBar: showTimeInMenuBar
            )
        }
        .store(in: &cancellables)
    }

    private func updateStatusItemAppearance() {
        updateStatusItemAppearance(
            state: engine.state,
            remainingSeconds: engine.remainingSeconds,
            breakRemainingSeconds: engine.breakRemainingSeconds,
            showTimeInMenuBar: settings.showTimeInMenuBar
        )
    }

    private func updateStatusItemAppearance(
        state: TimerState,
        remainingSeconds: Int,
        breakRemainingSeconds: Int,
        showTimeInMenuBar: Bool
    ) {
        guard let button = statusItem.button else { return }

        let symbolName = state.isActiveIcon ? "eye.fill" : "eye.slash"
        let formattedTime: String? = {
            guard showTimeInMenuBar else { return nil }
            switch state {
            case .onBreak:
                return "\(max(0, breakRemainingSeconds))s"
            case .preBreakWarning:
                return "\(max(1, remainingSeconds))s"
            case .running, .paused, .autoPaused:
                if remainingSeconds <= 0 {
                    return "0m"
                }
                let minutes = Int(ceil(Double(remainingSeconds) / 60.0))
                return "\(minutes)m"
            }
        }()
        let titleText = formattedTime.map { " \($0)" } ?? ""
        let iconOnly = !showTimeInMenuBar

        // Avoid redundant AppKit redraws when icon, text, and display mode are unchanged.
        if symbolName == lastRenderedSymbol
            && titleText == lastRenderedTitle
            && iconOnly == lastRenderedIconOnly {
            return
        }

        lastRenderedSymbol = symbolName
        lastRenderedTitle = titleText
        lastRenderedIconOnly = iconOnly

        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "EyeRest") {
            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .regular)
            let configured = image.withSymbolConfiguration(config) ?? image
            configured.isTemplate = true
            button.image = configured
        }

        if iconOnly {
            button.title = ""
            button.attributedTitle = NSAttributedString(string: "")
            button.imagePosition = .imageOnly
            statusItem.length = NSStatusItem.squareLength
        } else {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            button.imagePosition = .imageLeading
            button.attributedTitle = NSAttributedString(
                string: titleText,
                attributes: [.font: font]
            )
            statusItem.length = NSStatusItem.variableLength
        }
    }

    // MARK: - Popover Presentation

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
        installOutsideClickMonitor()
    }

    func popoverDidClose(_ notification: Notification) {
        removeOutsideClickMonitor()
    }

    private func installOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePopover()
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }
}
