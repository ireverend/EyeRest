import AppKit
import SwiftUI

private final class BreakOverlayWindow: NSWindow {
    var onEscapePressed: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onEscapePressed?()
        } else {
            super.keyDown(with: event)
        }
    }
}

private struct BreakOverlayView: View {
    @ObservedObject var timerManager: TimerManager

    private var ringProgress: Double {
        let total = max(1, timerManager.breakTotalSeconds)
        return min(1.0, max(0.0, Double(timerManager.displayedSeconds) / Double(total)))
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.28)
                .ignoresSafeArea()

            VStack(spacing: 26) {
                VStack(spacing: 10) {
                    Image(systemName: "eye")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.white.opacity(0.9))

                    Text("Look 20 feet away")
                        .font(.system(size: 36, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)

                    Text("Relax your eyes and blink slowly")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(.white.opacity(0.72))
                }

                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.16), lineWidth: 6)

                    Circle()
                        .trim(from: 0, to: ringProgress)
                        .stroke(
                            Color.white.opacity(0.92),
                            style: StrokeStyle(lineWidth: 6, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.9), value: ringProgress)

                    VStack(spacing: 2) {
                        Text("\(max(0, timerManager.displayedSeconds))")
                            .font(.system(size: 46, weight: .light, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                        Text("seconds")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.65))
                            .textCase(.uppercase)
                            .tracking(1.0)
                    }
                }
                .frame(width: 156, height: 156)

                HStack(spacing: 14) {
                    Button {
                        timerManager.delayBreak()
                    } label: {
                        Text("Delay \(timerManager.settings.delayDurationMinutes) min")
                            .font(.system(size: 14, weight: .medium))
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(OverlayCapsuleButtonStyle(isProminent: false))

                    Button {
                        timerManager.skipBreak()
                    } label: {
                        Text("Skip")
                            .font(.system(size: 14, weight: .medium))
                            .padding(.horizontal, 22)
                            .padding(.vertical, 9)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(OverlayCapsuleButtonStyle(isProminent: true))
                }

                Text("Press Esc to skip")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct OverlayCapsuleButtonStyle: ButtonStyle {
    let isProminent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isProminent ? Color.black.opacity(0.88) : Color.white.opacity(0.92))
            .background(
                Capsule()
                    .fill(isProminent
                          ? Color.white.opacity(configuration.isPressed ? 0.78 : 0.92)
                          : Color.white.opacity(configuration.isPressed ? 0.24 : 0.14))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(isProminent ? 0.0 : 0.25), lineWidth: 0.75)
            )
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

@MainActor
final class BreakOverlayController {
    private let timerManager: TimerManager
    private var windows: [BreakOverlayWindow] = []
    private var escapeKeyMonitor: Any?
    private nonisolated(unsafe) var screenObserver: NSObjectProtocol?
    private var isVisible = false

    init(timerManager: TimerManager) {
        self.timerManager = timerManager
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    func show() {
        guard !isVisible else { return }
        isVisible = true
        installScreenObserver()
        installEscapeMonitor()
        presentWindows(animated: true)
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        removeScreenObserver()
        removeEscapeMonitor()

        let activeWindows = windows
        windows = []

        guard !activeWindows.isEmpty else { return }

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.35
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            for window in activeWindows {
                window.animator().alphaValue = 0.0
            }
        }, completionHandler: {
            Task { @MainActor in
                for window in activeWindows {
                    window.orderOut(nil)
                    window.contentView = nil
                }
            }
        })
    }

    private func presentWindows(animated: Bool) {
        tearDownExistingWindowsImmediately()

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        var createdWindows: [BreakOverlayWindow] = []

        for screen in screens {
            let window = makeOverlayWindow(for: screen)
            window.alphaValue = animated ? 0.0 : 1.0
            window.orderFrontRegardless()
            createdWindows.append(window)
        }

        windows = createdWindows

        if let primaryWindow = createdWindows.first {
            NSApp.activate(ignoringOtherApps: true)
            primaryWindow.makeKeyAndOrderFront(nil)
        }

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.45
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                for window in createdWindows {
                    window.animator().alphaValue = 1.0
                }
            }
        }
    }

    private func makeOverlayWindow(for screen: NSScreen) -> BreakOverlayWindow {
        let frame = screen.frame
        let window = BreakOverlayWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.setFrame(frame, display: true)
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = false
        window.onEscapePressed = { [weak self] in
            self?.timerManager.skipBreak()
        }

        let effectView = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        effectView.autoresizingMask = [.width, .height]
        effectView.material = .fullScreenUI
        effectView.blendingMode = .behindWindow
        effectView.state = .active

        let hostingView = NSHostingView(rootView: BreakOverlayView(timerManager: timerManager))
        hostingView.frame = effectView.bounds
        hostingView.autoresizingMask = [.width, .height]
        effectView.addSubview(hostingView)

        window.contentView = effectView
        return window
    }

    private func tearDownExistingWindowsImmediately() {
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
        }
        windows = []
    }

    private func installEscapeMonitor() {
        guard escapeKeyMonitor == nil else { return }
        escapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor [weak self] in
                    self?.timerManager.skipBreak()
                }
                return nil
            }
            return event
        }
    }

    private func removeEscapeMonitor() {
        if let monitor = escapeKeyMonitor {
            NSEvent.removeMonitor(monitor)
            escapeKeyMonitor = nil
        }
    }

    private func installScreenObserver() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                self.presentWindows(animated: false)
            }
        }
    }

    private func removeScreenObserver() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
    }
}
