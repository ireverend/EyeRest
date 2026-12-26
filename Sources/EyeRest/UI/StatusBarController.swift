import AppKit
import Combine
import SwiftUI

@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let timerManager: TimerManager
    private let settings: SettingsStore
    private let popoverUIState = PopoverUIState()
    private let statusItem: NSStatusItem
    private let popover: NSPopover

    private var cancellables = Set<AnyCancellable>()
    private var lastRenderedSymbol: String?
    private var lastRenderedTitle: String?
    private var lastRenderedIconOnly: Bool?
    private var outsideClickMonitor: Any?
    private nonisolated(unsafe) var resignActiveObserver: NSObjectProtocol?

    init(timerManager: TimerManager, settings: SettingsStore) {
        self.timerManager = timerManager
        self.settings = settings
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        configureStatusButton()
        configurePopover()
        bindUpdates()
        updateStatusItemAppearance(
            state: timerManager.state,
            displayedSeconds: timerManager.displayedSeconds,
            showTimeInMenuBar: settings.showTimeInMenuBar
        )
    }

    deinit {
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
        }
    }

    func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
        removeDismissMonitors()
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
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.delegate = self

        let rootView = PopoverView(
            timerManager: timerManager,
            settings: settings,
            uiState: popoverUIState,
            onTakeBreakNow: { [weak self] in
                self?.closePopover()
                self?.timerManager.takeBreakNow()
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )
        let hostingController = NSHostingController(rootView: rootView)
        popover.contentViewController = hostingController
    }

    private func bindUpdates() {
        Publishers.CombineLatest3(
            timerManager.$state,
            timerManager.$displayedSeconds,
            settings.$showTimeInMenuBar
        )
        .sink { [weak self] state, displayedSeconds, showTimeInMenuBar in
            self?.updateStatusItemAppearance(
                state: state,
                displayedSeconds: displayedSeconds,
                showTimeInMenuBar: showTimeInMenuBar
            )
        }
        .store(in: &cancellables)
    }

    private func updateStatusItemAppearance(
        state: TimerState,
        displayedSeconds: Int,
        showTimeInMenuBar: Bool
    ) {
        guard let button = statusItem.button else { return }

        let symbolName = state.isActiveIcon ? "eye.fill" : "eye.slash"
        let formattedTime: String? = {
            guard showTimeInMenuBar else { return nil }
            switch state {
            case .onBreak:
                return "\(max(0, displayedSeconds))s"
            case .running:
                if displayedSeconds > 0 && displayedSeconds <= TimerManager.preBreakWarningLeadSeconds {
                    return "\(displayedSeconds)s"
                }
                if displayedSeconds <= 0 {
                    return "0m"
                }
                let minutes = Int(ceil(Double(displayedSeconds) / 60.0))
                return "\(minutes)m"
            case .pausedManually, .autoPaused:
                if displayedSeconds <= 0 {
                    return "0m"
                }
                let minutes = Int(ceil(Double(displayedSeconds) / 60.0))
                return "\(minutes)m"
            }
        }()

        let titleText = formattedTime.map { " \($0)" } ?? ""
        let iconOnly = !showTimeInMenuBar

        // Only update the menu bar item when the icon, rendered text, or mode actually changes.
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
        installDismissMonitors()
    }

    func popoverDidClose(_ notification: Notification) {
        removeDismissMonitors()
    }

    private func installDismissMonitors() {
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.closePopover()
                }
            }
        }

        if resignActiveObserver == nil {
            resignActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.closePopover()
                }
            }
        }
    }

    private func removeDismissMonitors() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        if let observer = resignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            resignActiveObserver = nil
        }
    }
}
