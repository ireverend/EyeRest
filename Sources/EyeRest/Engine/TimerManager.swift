import AppKit
import Combine
import Foundation

enum TimerState: Equatable {
    case running(endDate: Date)
    case pausedManually(remaining: TimeInterval)
    case autoPaused(remaining: TimeInterval, reason: String)
    case onBreak(endDate: Date)

    var isActiveIcon: Bool {
        switch self {
        case .running, .onBreak:
            return true
        case .pausedManually, .autoPaused:
            return false
        }
    }

    var shortStatusLabel: String {
        switch self {
        case .running:
            return "Active"
        case .onBreak:
            return "On Break"
        case .pausedManually:
            return "Paused"
        case .autoPaused:
            return "Auto-Paused"
        }
    }

    var isManuallyPaused: Bool {
        if case .pausedManually = self { return true }
        return false
    }

    var isOnBreak: Bool {
        if case .onBreak = self { return true }
        return false
    }
}

@MainActor
final class TimerManager: ObservableObject {
    static let preBreakWarningLeadSeconds = 10
    static let reasonIdle = "Idle"
    static let reasonLocked = "Locked"
    static let reasonFullScreen = "Full-Screen"

    let settings: SettingsStore
    private let activityMonitor: SystemActivityMonitor

    @Published private(set) var state: TimerState
    @Published private(set) var displayedSeconds: Int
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
    private var lastActivityPollDate: Date = .distantPast
    private var cancellables = Set<AnyCancellable>()

    init(settings: SettingsStore, activityMonitor: SystemActivityMonitor = SystemActivityMonitor()) {
        self.settings = settings
        self.activityMonitor = activityMonitor

        let initialWorkSeconds = settings.workIntervalSeconds
        let initialEndDate = Date().addingTimeInterval(TimeInterval(initialWorkSeconds))
        self.state = .running(endDate: initialEndDate)
        self.displayedSeconds = initialWorkSeconds
        self.breakTotalSeconds = settings.breakDurationSeconds
        self.lastConfiguredWorkSeconds = initialWorkSeconds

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

    // MARK: - Wall-Clock Computations

    var remainingTimeInterval: TimeInterval {
        switch state {
        case .running(let endDate), .onBreak(let endDate):
            return max(0, endDate.timeIntervalSinceNow)
        case .pausedManually(let remaining), .autoPaused(let remaining, _):
            return max(0, remaining)
        }
    }

    var isPreBreakWarningActive: Bool {
        if case .running = state {
            return displayedSeconds > 0 && displayedSeconds <= Self.preBreakWarningLeadSeconds
        }
        return false
    }

    var formattedCountdown: String {
        switch state {
        case .onBreak:
            return "\(max(0, displayedSeconds))s"
        case .running, .pausedManually, .autoPaused:
            let total = max(0, displayedSeconds)
            let minutes = total / 60
            let seconds = total % 60
            return String(format: "%02d:%02d", minutes, seconds)
        }
    }

    var workProgress: Double {
        let total = max(1, settings.workIntervalSeconds)
        let elapsed = max(0, total - displayedSeconds)
        return min(1.0, max(0.0, Double(elapsed) / Double(total)))
    }

    var breakProgress: Double {
        let total = max(1, breakTotalSeconds)
        let elapsed = max(0, total - displayedSeconds)
        return min(1.0, max(0.0, Double(elapsed) / Double(total)))
    }

    // MARK: - User Actions (Instant, Synchronous State Transitions)

    func togglePauseResume() {
        switch state {
        case .running(let endDate):
            pauseManually(remaining: max(1, endDate.timeIntervalSinceNow))
        case .pausedManually(let remaining):
            resumeFromPause(remaining: remaining, wasFullScreenAutoPaused: false)
        case .autoPaused(let remaining, let reason):
            resumeFromPause(remaining: remaining, wasFullScreenAutoPaused: reason == Self.reasonFullScreen)
        case .onBreak:
            break
        }
    }

    func pauseManually() {
        switch state {
        case .running(let endDate):
            pauseManually(remaining: max(1, endDate.timeIntervalSinceNow))
        case .autoPaused(let remaining, _):
            pauseManually(remaining: max(1, remaining))
        case .pausedManually, .onBreak:
            break
        }
    }

    private func pauseManually(remaining: TimeInterval) {
        overriddenFullScreenPID = nil
        onHidePreBreakPill?()
        let frozen = max(1, remaining)
        let frozenSeconds = Int(ceil(frozen))
        displayedSeconds = frozenSeconds
        state = .pausedManually(remaining: frozen)
        stopTimer()
    }

    private func resumeFromPause(remaining: TimeInterval, wasFullScreenAutoPaused: Bool) {
        if wasFullScreenAutoPaused {
            overriddenFullScreenPID = lastNonSelfFrontmostPID
        } else if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  frontPID != ProcessInfo.processInfo.processIdentifier {
            overriddenFullScreenPID = frontPID
        }

        let targetRemaining = remaining > 0 ? remaining : TimeInterval(settings.workIntervalSeconds)
        let endDate = Date().addingTimeInterval(targetRemaining)
        let seconds = Int(max(0, ceil(targetRemaining)))

        displayedSeconds = seconds
        state = .running(endDate: endDate)
        lastActivityPollDate = Date()

        if seconds > 0 && seconds <= Self.preBreakWarningLeadSeconds {
            onShowPreBreakPill?()
        } else {
            onHidePreBreakPill?()
        }

        startTimerIfNeeded()
    }

    func takeBreakNow() {
        onHidePreBreakPill?()
        beginBreak()
    }

    func resetTimer() {
        onHidePreBreakPill?()
        if state.isOnBreak {
            onHideBreakOverlay?()
        }
        overriddenFullScreenPID = nil

        let workSeconds = settings.workIntervalSeconds
        displayedSeconds = workSeconds

        switch state {
        case .pausedManually:
            state = .pausedManually(remaining: TimeInterval(workSeconds))
            stopTimer()
        case .running, .autoPaused, .onBreak:
            let endDate = Date().addingTimeInterval(TimeInterval(workSeconds))
            state = .running(endDate: endDate)
            lastActivityPollDate = Date()
            startTimerIfNeeded()
        }
    }

    func delayBreak() {
        onHidePreBreakPill?()
        if state.isOnBreak {
            onHideBreakOverlay?()
        }
        let delaySeconds = settings.delayDurationSeconds
        let endDate = Date().addingTimeInterval(TimeInterval(delaySeconds))
        displayedSeconds = delaySeconds
        state = .running(endDate: endDate)
        lastActivityPollDate = Date()
        startTimerIfNeeded()
    }

    func skipBreak() {
        onHidePreBreakPill?()
        if state.isOnBreak {
            onHideBreakOverlay?()
        }
        let workSeconds = settings.workIntervalSeconds
        let endDate = Date().addingTimeInterval(TimeInterval(workSeconds))
        displayedSeconds = workSeconds
        state = .running(endDate: endDate)
        lastActivityPollDate = Date()
        startTimerIfNeeded()
    }

    // MARK: - Lightweight 0.25s Wall-Clock Timer

    private func startTimerIfNeeded() {
        switch state {
        case .pausedManually:
            stopTimer()
            return
        case .autoPaused(_, let reason) where reason == Self.reasonLocked:
            stopTimer()
            return
        case .running, .onBreak, .autoPaused:
            break
        }

        guard tickTimer == nil else { return }

        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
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
        let now = Date()

        switch state {
        case .pausedManually:
            stopTimer()
            return

        case .running(let endDate):
            if now.timeIntervalSince(lastActivityPollDate) >= 1.0 {
                lastActivityPollDate = now
                if checkAndApplyAutoPause(currentEndDate: endDate) {
                    return
                }
            }

            let remaining = max(0, endDate.timeIntervalSince(now))
            let newSeconds = Int(ceil(remaining))

            if newSeconds != displayedSeconds {
                displayedSeconds = newSeconds
            }

            if remaining <= 0 {
                onHidePreBreakPill?()
                beginBreak()
            } else if newSeconds <= Self.preBreakWarningLeadSeconds {
                onShowPreBreakPill?()
            } else {
                onHidePreBreakPill?()
            }

        case .autoPaused(let remaining, let reason):
            if reason == Self.reasonLocked {
                stopTimer()
                return
            }

            guard now.timeIntervalSince(lastActivityPollDate) >= 1.0 else { return }
            lastActivityPollDate = now

            if reason == Self.reasonIdle {
                let idleSeconds = activityMonitor.secondsSinceLastUserInput()
                if idleSeconds < SystemActivityMonitor.activeResumeThresholdSeconds {
                    resumeFromAutoPause(remaining: remaining)
                }
            } else if reason == Self.reasonFullScreen {
                // Do not change full-screen auto-pause state while EyeRest's own popover is frontmost.
                if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                   frontPID == ProcessInfo.processInfo.processIdentifier {
                    return
                }
                if !settings.autoPauseFullScreen || !activityMonitor.isFrontmostAppFullScreen() {
                    resumeFromAutoPause(remaining: remaining)
                }
            }

        case .onBreak(let endDate):
            let remaining = max(0, endDate.timeIntervalSince(now))
            let newSeconds = Int(ceil(remaining))

            if newSeconds != displayedSeconds {
                displayedSeconds = newSeconds
            }

            if remaining <= 0 {
                completeBreakNaturally()
            }
        }
    }

    // MARK: - Break Lifecycle

    private func beginBreak() {
        let breakSeconds = settings.breakDurationSeconds
        let endDate = Date().addingTimeInterval(TimeInterval(breakSeconds))
        breakTotalSeconds = breakSeconds
        displayedSeconds = breakSeconds
        state = .onBreak(endDate: endDate)
        startTimerIfNeeded()
        onShowBreakOverlay?()
    }

    private func completeBreakNaturally() {
        playCompletionChimeIfEnabled()
        onHideBreakOverlay?()
        let workSeconds = settings.workIntervalSeconds
        let endDate = Date().addingTimeInterval(TimeInterval(workSeconds))
        displayedSeconds = workSeconds
        state = .running(endDate: endDate)
        lastActivityPollDate = Date()
        startTimerIfNeeded()
    }

    private func playCompletionChimeIfEnabled() {
        guard settings.playCompletionChime else { return }
        let sound = NSSound(named: NSSound.Name("Glass")) ?? NSSound(named: NSSound.Name("Tink"))
        sound?.volume = 0.35
        sound?.play()
    }

    // MARK: - Smart Auto-Pause (Strictly Protected Against Manual Pause)

    /// Returns true if state transitioned from `.running` to `.autoPaused`.
    private func checkAndApplyAutoPause(currentEndDate: Date) -> Bool {
        if case .pausedManually = state { return false }

        if shouldAutoPauseForIdle() {
            let frozen = max(1, currentEndDate.timeIntervalSinceNow)
            onHidePreBreakPill?()
            displayedSeconds = Int(ceil(frozen))
            state = .autoPaused(remaining: frozen, reason: Self.reasonIdle)
            return true
        }

        if shouldAutoPauseForFullScreen() {
            let frozen = max(1, currentEndDate.timeIntervalSinceNow)
            onHidePreBreakPill?()
            displayedSeconds = Int(ceil(frozen))
            state = .autoPaused(remaining: frozen, reason: Self.reasonFullScreen)
            return true
        }

        return false
    }

    private func shouldAutoPauseForIdle() -> Bool {
        activityMonitor.secondsSinceLastUserInput() > SystemActivityMonitor.idleThresholdSeconds
    }

    private func shouldAutoPauseForFullScreen() -> Bool {
        guard settings.autoPauseFullScreen else { return false }
        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            if frontPID == ProcessInfo.processInfo.processIdentifier {
                return false
            }
            if let overriddenPID = overriddenFullScreenPID, frontPID == overriddenPID {
                return false
            }
        }
        return activityMonitor.isFrontmostAppFullScreen()
    }

    private func resumeFromAutoPause(remaining: TimeInterval) {
        if case .pausedManually = state { return }

        if shouldAutoPauseForIdle() {
            let frozen = max(1, remaining)
            displayedSeconds = Int(ceil(frozen))
            state = .autoPaused(remaining: frozen, reason: Self.reasonIdle)
            startTimerIfNeeded()
            return
        }

        if shouldAutoPauseForFullScreen() {
            let frozen = max(1, remaining)
            displayedSeconds = Int(ceil(frozen))
            state = .autoPaused(remaining: frozen, reason: Self.reasonFullScreen)
            startTimerIfNeeded()
            return
        }

        let targetRemaining = remaining > 0 ? remaining : TimeInterval(settings.workIntervalSeconds)
        let endDate = Date().addingTimeInterval(targetRemaining)
        let seconds = Int(ceil(targetRemaining))

        displayedSeconds = seconds
        state = .running(endDate: endDate)
        lastActivityPollDate = Date()

        if seconds > 0 && seconds <= Self.preBreakWarningLeadSeconds {
            onShowPreBreakPill?()
        }
        startTimerIfNeeded()
    }

    private func handleSystemSleepOrLock() {
        // Critical rule: never override manual pause.
        if case .pausedManually = state { return }

        switch state {
        case .running(let endDate):
            wasOnBreakBeforeSleep = false
            onHidePreBreakPill?()
            let frozen = max(1, endDate.timeIntervalSinceNow)
            sleepOrLockDate = Date()
            displayedSeconds = Int(ceil(frozen))
            state = .autoPaused(remaining: frozen, reason: Self.reasonLocked)
            stopTimer()

        case .onBreak:
            wasOnBreakBeforeSleep = true
            onHideBreakOverlay?()
            let workSeconds = settings.workIntervalSeconds
            sleepOrLockDate = Date()
            displayedSeconds = workSeconds
            state = .autoPaused(remaining: TimeInterval(workSeconds), reason: Self.reasonLocked)
            stopTimer()

        case .autoPaused(let remaining, _):
            wasOnBreakBeforeSleep = false
            sleepOrLockDate = Date()
            displayedSeconds = Int(ceil(max(1, remaining)))
            state = .autoPaused(remaining: max(1, remaining), reason: Self.reasonLocked)
            stopTimer()

        case .pausedManually:
            return
        }
    }

    private func handleSystemWakeOrUnlock() {
        // Critical rule: never override manual pause.
        if case .pausedManually = state { return }

        guard case .autoPaused(let remaining, let reason) = state,
              reason == Self.reasonLocked else {
            return
        }

        let awayDuration = sleepOrLockDate.map { Date().timeIntervalSince($0) } ?? 0
        sleepOrLockDate = nil

        let targetRemaining: TimeInterval
        if wasOnBreakBeforeSleep || awayDuration >= Double(settings.breakDurationSeconds) {
            targetRemaining = TimeInterval(settings.workIntervalSeconds)
        } else {
            targetRemaining = remaining
        }
        wasOnBreakBeforeSleep = false

        resumeFromAutoPause(remaining: targetRemaining)
    }

    private func handleFrontmostAppOrSpaceChanged() {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            if frontPID == selfPID {
                // Ignore EyeRest itself activating when opening the popover.
                return
            }
            if frontPID != lastNonSelfFrontmostPID {
                lastNonSelfFrontmostPID = frontPID
                if frontPID != overriddenFullScreenPID {
                    overriddenFullScreenPID = nil
                }
            }
        }

        // Critical rule: never override manual pause.
        if case .pausedManually = state { return }

        switch state {
        case .autoPaused(let remaining, let reason) where reason == Self.reasonFullScreen:
            if !settings.autoPauseFullScreen || !activityMonitor.isFrontmostAppFullScreen() {
                resumeFromAutoPause(remaining: remaining)
            }

        case .running(let endDate):
            if shouldAutoPauseForFullScreen() {
                let frozen = max(1, endDate.timeIntervalSinceNow)
                onHidePreBreakPill?()
                displayedSeconds = Int(ceil(frozen))
                state = .autoPaused(remaining: frozen, reason: Self.reasonFullScreen)
            }

        case .pausedManually, .autoPaused, .onBreak:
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
                let currentRemaining = Int(ceil(self.remainingTimeInterval))
                let shouldAdoptNewInterval =
                    currentRemaining == self.lastConfiguredWorkSeconds || currentRemaining > newSeconds

                self.lastConfiguredWorkSeconds = newSeconds

                guard shouldAdoptNewInterval else { return }

                switch self.state {
                case .running:
                    let endDate = Date().addingTimeInterval(TimeInterval(newSeconds))
                    self.displayedSeconds = newSeconds
                    self.state = .running(endDate: endDate)
                case .pausedManually:
                    self.displayedSeconds = newSeconds
                    self.state = .pausedManually(remaining: TimeInterval(newSeconds))
                case .autoPaused(_, let reason):
                    self.displayedSeconds = newSeconds
                    self.state = .autoPaused(remaining: TimeInterval(newSeconds), reason: reason)
                case .onBreak:
                    break
                }
            }
            .store(in: &cancellables)

        settings.$autoPauseFullScreen
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                if !enabled,
                   case .autoPaused(let remaining, let reason) = self.state,
                   reason == Self.reasonFullScreen {
                    self.resumeFromAutoPause(remaining: remaining)
                }
            }
            .store(in: &cancellables)
    }
}
