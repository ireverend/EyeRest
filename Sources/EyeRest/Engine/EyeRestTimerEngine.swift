import AppKit
import Combine
import Foundation

enum AutoPauseReason: Equatable {
    case idle
    case screenLocked
    case fullScreen

    var label: String {
        switch self {
        case .idle:
            return "Idle"
        case .screenLocked:
            return "Locked"
        case .fullScreen:
            return "Full-Screen"
        }
    }
}

enum TimerState: Equatable {
    case running
    case paused
    case autoPaused(AutoPauseReason)
    case preBreakWarning
    case onBreak

    var isActiveIcon: Bool {
        switch self {
        case .running, .preBreakWarning, .onBreak:
            return true
        case .paused, .autoPaused:
            return false
        }
    }

    var statusLabel: String {
        switch self {
        case .running:
            return "Active"
        case .preBreakWarning:
            return "Break Soon"
        case .onBreak:
            return "On Break"
        case .paused:
            return "Paused"
        case .autoPaused(let reason):
            return "Auto-Paused (\(reason.label))"
        }
    }

    var shortStatusLabel: String {
        switch self {
        case .running, .preBreakWarning, .onBreak:
            return "Active"
        case .paused:
            return "Paused"
        case .autoPaused:
            return "Auto-Paused"
        }
    }
}

@MainActor
final class EyeRestTimerEngine: ObservableObject {
    static let preBreakWarningLeadSeconds = 10

    let settings: SettingsStore
    private let activityMonitor: SystemActivityMonitor

    @Published private(set) var state: TimerState = .running
    @Published private(set) var remainingSeconds: Int
    @Published private(set) var breakRemainingSeconds: Int
    @Published private(set) var breakTotalSeconds: Int

    var onShowPreBreakPill: (() -> Void)?
    var onHidePreBreakPill: (() -> Void)?
    var onShowBreakOverlay: (() -> Void)?
    var onHideBreakOverlay: (() -> Void)?

    private nonisolated(unsafe) var tickTimer: Timer?
    private var sleepOrLockDate: Date?
    private var wasOnBreakBeforeSleep: Bool = false
    private var lastConfiguredWorkSeconds: Int
    private var lastNonSelfFrontmostPID: pid_t?
    private var overriddenFullScreenPID: pid_t?
    private var cancellables = Set<AnyCancellable>()

    init(settings: SettingsStore, activityMonitor: SystemActivityMonitor = SystemActivityMonitor()) {
        self.settings = settings
        self.activityMonitor = activityMonitor
        self.remainingSeconds = settings.workIntervalSeconds
        self.breakRemainingSeconds = settings.breakDurationSeconds
        self.breakTotalSeconds = settings.breakDurationSeconds
        self.lastConfiguredWorkSeconds = settings.workIntervalSeconds

        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           frontPID != ProcessInfo.processInfo.processIdentifier {
            self.lastNonSelfFrontmostPID = frontPID
        }

        bindActivityMonitor()
        bindSettings()
        startTimerIfNeeded()
    }

    deinit {
        tickTimer?.invalidate()
    }

    // MARK: - Formatting & Progress

    var formattedWorkCountdown: String {
        let minutes = remainingSeconds / 60
        let seconds = remainingSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    var menuBarTimeText: String? {
        guard settings.showTimeInMenuBar else { return nil }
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
    }

    var workProgress: Double {
        let total = max(1, settings.workIntervalSeconds)
        let elapsed = max(0, total - remainingSeconds)
        return min(1.0, max(0.0, Double(elapsed) / Double(total)))
    }

    var breakProgress: Double {
        let total = max(1, breakTotalSeconds)
        let elapsed = max(0, total - breakRemainingSeconds)
        return min(1.0, max(0.0, Double(elapsed) / Double(total)))
    }

    // MARK: - User Actions

    func toggleStartPause() {
        switch state {
        case .paused:
            resumeManually()
        case .autoPaused:
            resumeManually()
        case .running, .preBreakWarning:
            overriddenFullScreenPID = nil
            dismissPreBreakPillIfNeeded()
            state = .paused
            stopTimer()
        case .onBreak:
            // Do nothing while overlay is up; user uses Skip/Delay on overlay.
            break
        }
    }

    private func resumeManually() {
        let wasFullScreenAutoPaused = (state == .autoPaused(.fullScreen))
        if wasFullScreenAutoPaused {
            overriddenFullScreenPID = lastNonSelfFrontmostPID
        } else if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  frontPID != ProcessInfo.processInfo.processIdentifier {
            overriddenFullScreenPID = frontPID
        }

        if remainingSeconds <= 0 {
            remainingSeconds = settings.workIntervalSeconds
        }

        if remainingSeconds <= Self.preBreakWarningLeadSeconds {
            state = .preBreakWarning
            onShowPreBreakPill?()
        } else {
            state = .running
        }
        restartTimer()
    }

    func takeBreakNow() {
        dismissPreBreakPillIfNeeded()
        beginBreak()
    }

    func resetTimer() {
        dismissPreBreakPillIfNeeded()
        if state == .onBreak {
            onHideBreakOverlay?()
        }
        remainingSeconds = settings.workIntervalSeconds
        if state != .paused {
            state = .running
            startTimerIfNeeded()
        }
    }

    func delayBreak() {
        dismissPreBreakPillIfNeeded()
        if state == .onBreak {
            onHideBreakOverlay?()
        }
        remainingSeconds = settings.delayDurationSeconds
        state = .running
        startTimerIfNeeded()
    }

    func skipBreak() {
        dismissPreBreakPillIfNeeded()
        if state == .onBreak {
            onHideBreakOverlay?()
        }
        remainingSeconds = settings.workIntervalSeconds
        state = .running
        startTimerIfNeeded()
    }

    // MARK: - Timer Management (Single 1-Second Timer Only While Active)

    private func restartTimer() {
        stopTimer()
        startTimerIfNeeded()
    }

    private func startTimerIfNeeded() {
        guard state != .paused, state != .autoPaused(.screenLocked) else {
            stopTimer()
            return
        }
        guard tickTimer == nil else { return }

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleTick()
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func stopTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func handleTick() {
        switch state {
        case .paused, .autoPaused(.screenLocked):
            stopTimer()

        case .running:
            if shouldAutoPauseForIdle() {
                state = .autoPaused(.idle)
                return
            }
            if shouldAutoPauseForFullScreen() {
                state = .autoPaused(.fullScreen)
                return
            }

            remainingSeconds = max(0, remainingSeconds - 1)

            if remainingSeconds == 0 {
                beginBreak()
            } else if remainingSeconds <= Self.preBreakWarningLeadSeconds {
                state = .preBreakWarning
                onShowPreBreakPill?()
            }

        case .preBreakWarning:
            if shouldAutoPauseForIdle() {
                dismissPreBreakPillIfNeeded()
                state = .autoPaused(.idle)
                return
            }
            if shouldAutoPauseForFullScreen() {
                dismissPreBreakPillIfNeeded()
                state = .autoPaused(.fullScreen)
                return
            }

            remainingSeconds = max(0, remainingSeconds - 1)

            if remainingSeconds == 0 {
                dismissPreBreakPillIfNeeded()
                beginBreak()
            }

        case .autoPaused(.idle):
            let idleSeconds = activityMonitor.secondsSinceLastUserInput()
            if idleSeconds < SystemActivityMonitor.activeResumeThresholdSeconds {
                resumeFromAutoPause()
            }

        case .autoPaused(.fullScreen):
            // Ignore checks while EyeRest itself is frontmost (e.g. user inspecting the popover).
            if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
               frontPID == ProcessInfo.processInfo.processIdentifier {
                return
            }
            if !settings.autoPauseFullScreen || !activityMonitor.isFrontmostAppFullScreen() {
                resumeFromAutoPause()
            }

        case .onBreak:
            breakRemainingSeconds = max(0, breakRemainingSeconds - 1)
            if breakRemainingSeconds == 0 {
                completeBreakNaturally()
            }
        }
    }

    // MARK: - Break Lifecycle

    private func beginBreak() {
        breakTotalSeconds = settings.breakDurationSeconds
        breakRemainingSeconds = settings.breakDurationSeconds
        state = .onBreak
        startTimerIfNeeded()
        onShowBreakOverlay?()
    }

    private func completeBreakNaturally() {
        playCompletionChimeIfEnabled()
        onHideBreakOverlay?()
        remainingSeconds = settings.workIntervalSeconds
        state = .running
        startTimerIfNeeded()
    }

    private func dismissPreBreakPillIfNeeded() {
        if state == .preBreakWarning {
            onHidePreBreakPill?()
        }
    }

    private func playCompletionChimeIfEnabled() {
        guard settings.playCompletionChime else { return }
        let sound = NSSound(named: NSSound.Name("Glass")) ?? NSSound(named: NSSound.Name("Tink"))
        sound?.volume = 0.35
        sound?.play()
    }

    // MARK: - Smart Auto-Pause Helpers

    private func shouldAutoPauseForIdle() -> Bool {
        activityMonitor.secondsSinceLastUserInput() > SystemActivityMonitor.idleThresholdSeconds
    }

    private func shouldAutoPauseForFullScreen() -> Bool {
        guard settings.autoPauseFullScreen else { return false }
        if let overriddenPID = overriddenFullScreenPID,
           let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           frontPID == overriddenPID {
            return false
        }
        return activityMonitor.isFrontmostAppFullScreen()
    }

    private func resumeFromAutoPause() {
        if shouldAutoPauseForIdle() {
            state = .autoPaused(.idle)
            return
        }
        if shouldAutoPauseForFullScreen() {
            state = .autoPaused(.fullScreen)
            return
        }

        if remainingSeconds > 0 && remainingSeconds <= Self.preBreakWarningLeadSeconds {
            state = .preBreakWarning
            onShowPreBreakPill?()
        } else {
            if remainingSeconds <= 0 {
                remainingSeconds = settings.workIntervalSeconds
            }
            state = .running
        }
        startTimerIfNeeded()
    }

    private func handleSystemSleepOrLock() {
        guard state != .paused else { return }

        if state == .onBreak {
            wasOnBreakBeforeSleep = true
            onHideBreakOverlay?()
        } else {
            wasOnBreakBeforeSleep = false
        }

        dismissPreBreakPillIfNeeded()
        sleepOrLockDate = Date()
        state = .autoPaused(.screenLocked)
        stopTimer()
    }

    private func handleSystemWakeOrUnlock() {
        guard state == .autoPaused(.screenLocked) else { return }

        let awayDuration = sleepOrLockDate.map { Date().timeIntervalSince($0) } ?? 0
        sleepOrLockDate = nil

        if wasOnBreakBeforeSleep || awayDuration >= Double(settings.breakDurationSeconds) {
            remainingSeconds = settings.workIntervalSeconds
        }
        wasOnBreakBeforeSleep = false

        resumeFromAutoPause()
    }

    private func handleFrontmostAppOrSpaceChanged() {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            if frontPID == selfPID {
                // Don't let opening EyeRest's own popover alter full-screen auto-pause state.
                return
            }
            if frontPID != lastNonSelfFrontmostPID {
                lastNonSelfFrontmostPID = frontPID
                if frontPID != overriddenFullScreenPID {
                    overriddenFullScreenPID = nil
                }
            }
        }

        switch state {
        case .autoPaused(.fullScreen):
            // Ignore checks while EyeRest itself is frontmost (e.g. user inspecting the popover).
            if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
               frontPID == ProcessInfo.processInfo.processIdentifier {
                return
            }
            if !settings.autoPauseFullScreen || !activityMonitor.isFrontmostAppFullScreen() {
                resumeFromAutoPause()
            }
        case .running, .preBreakWarning:
            if shouldAutoPauseForFullScreen() {
                dismissPreBreakPillIfNeeded()
                state = .autoPaused(.fullScreen)
            }
        default:
            break
        }
    }

    // MARK: - Bindings

    private func bindActivityMonitor() {
        activityMonitor.onSystemDidSleepOrLock = { [weak self] in
            self?.handleSystemSleepOrLock()
        }
        activityMonitor.onSystemDidWakeOrUnlock = { [weak self] in
            self?.handleSystemWakeOrUnlock()
        }
        activityMonitor.onFrontmostAppOrSpaceChanged = { [weak self] in
            self?.handleFrontmostAppOrSpaceChanged()
        }
    }

    private func bindSettings() {
        settings.$workIntervalMinutes
            .dropFirst()
            .sink { [weak self] newMinutes in
                guard let self else { return }
                let newSeconds = newMinutes * 60
                if self.remainingSeconds == self.lastConfiguredWorkSeconds || self.remainingSeconds > newSeconds {
                    self.remainingSeconds = newSeconds
                }
                self.lastConfiguredWorkSeconds = newSeconds
            }
            .store(in: &cancellables)

        settings.$autoPauseFullScreen
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                if !enabled, self.state == .autoPaused(.fullScreen) {
                    self.resumeFromAutoPause()
                }
            }
            .store(in: &cancellables)
    }
}
