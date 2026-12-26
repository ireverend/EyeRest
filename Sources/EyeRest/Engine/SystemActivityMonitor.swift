import AppKit
import CoreGraphics
import Foundation

/// Monitors sleep/lock events, user idle time, and frontmost full-screen windows
/// without requesting Screen Recording or Accessibility permissions.
@MainActor
final class SystemActivityMonitor {
    static let idleThresholdSeconds: TimeInterval = 120
    static let activeResumeThresholdSeconds: TimeInterval = 5

    var onSystemDidSleepOrLock: (() -> Void)?
    var onSystemDidWakeOrUnlock: (() -> Void)?
    var onFrontmostAppOrSpaceChanged: (() -> Void)?

    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []

    init() {
        setupWorkspaceObservers()
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
    }

    /// Returns seconds elapsed since the user's last mouse, keyboard, or trackpad event.
    func secondsSinceLastUserInput() -> TimeInterval {
        // CoreGraphics kCGAnyInputEventType (~0) reports time since any user input event.
        // Fall back to .null only if constructing rawValue ~0 were ever nil.
        let eventType = CGEventType(rawValue: ~0) ?? .null
        let elapsed = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: eventType)
        return max(0, elapsed)
    }

    /// Returns true when the frontmost application has an on-screen standard window
    /// covering the full bounds of any connected display (e.g., full-screen video, game, or Space),
    /// using window geometry metadata only (no ScreenCaptureKit / Screen Recording permission).
    func isFrontmostAppFullScreen() -> Bool {
        guard let frontmostApp = NSWorkspace.shared.frontmostApplication else {
            return false
        }

        let frontPID = frontmostApp.processIdentifier
        if frontPID == ProcessInfo.processInfo.processIdentifier {
            return false
        }

        // Ignore desktop/system chrome processes
        if let bundleID = frontmostApp.bundleIdentifier,
           bundleID == "com.apple.finder" || bundleID == "com.apple.dock" || bundleID == "com.apple.loginwindow" {
            return false
        }

        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windowList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return false
        }

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return false }

        // CoreGraphics global coordinate space originates at the top-left of the primary screen (screens[0]).
        let primaryScreenHeight = screens[0].frame.height

        for windowInfo in windowList {
            guard let ownerPID = windowInfo[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == frontPID else {
                continue
            }

            // Standard application windows live at layer 0.
            let layer = windowInfo[kCGWindowLayer as String] as? Int ?? -1
            guard layer == 0 else { continue }

            // Skip completely transparent helper windows.
            if let alpha = windowInfo[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                continue
            }

            guard let boundsDict = windowInfo[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }

            // Convert CG top-left coordinates to Cocoa bottom-left screen coordinates.
            let cocoaRect = CGRect(
                x: cgRect.origin.x,
                y: primaryScreenHeight - cgRect.origin.y - cgRect.height,
                width: cgRect.width,
                height: cgRect.height
            )

            for screen in screens {
                let frame = screen.frame
                let tolerance: CGFloat = 4.0
                let coversWidth = cocoaRect.width >= (frame.width - tolerance)
                let coversHeight = cocoaRect.height >= (frame.height - tolerance)

                // Ensure the window is actually positioned on this screen.
                let intersection = cocoaRect.intersection(frame)
                let coversMostOfScreen =
                    !intersection.isNull &&
                    intersection.width >= (frame.width - tolerance) &&
                    intersection.height >= (frame.height - tolerance)

                if coversWidth && coversHeight && coversMostOfScreen {
                    // Distinguish true full-screen (which hides/covers menu bar) from a merely maximized window
                    // when menu bar is visible on that screen.
                    let menuBarHeight = frame.maxY - screen.visibleFrame.maxY
                    if menuBarHeight > 2 {
                        // A normal window cannot overlap the visible menu bar; a full-screen window covers up to frame.maxY.
                        if cocoaRect.maxY >= (frame.maxY - tolerance) {
                            return true
                        }
                    } else {
                        // Menu bar is auto-hidden or this is a dedicated full-screen Space.
                        return true
                    }
                }
            }
        }

        return false
    }

    private func setupWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter

        let pauseNotifications: [Notification.Name] = [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.willSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification
        ]

        for name in pauseNotifications {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onSystemDidSleepOrLock?()
                }
            }
            workspaceObservers.append(token)
        }

        let resumeNotifications: [Notification.Name] = [
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification
        ]

        for name in resumeNotifications {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onSystemDidWakeOrUnlock?()
                }
            }
            workspaceObservers.append(token)
        }

        let contextNotifications: [Notification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification
        ]

        for name in contextNotifications {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onFrontmostAppOrSpaceChanged?()
                }
            }
            workspaceObservers.append(token)
        }
    }
}
