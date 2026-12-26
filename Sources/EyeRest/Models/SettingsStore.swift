import Combine
import Foundation
import ServiceManagement

@MainActor
final class SettingsStore: ObservableObject {
    static let workIntervalPresets: [Int] = [15, 20, 30, 45]
    static let breakDurationPresets: [Int] = [15, 20, 30, 60]
    static let defaultDelayDurationMinutes: Int = 5

    private enum Keys {
        static let workIntervalMinutes = "EyeRest.workIntervalMinutes"
        static let breakDurationSeconds = "EyeRest.breakDurationSeconds"
        static let delayDurationMinutes = "EyeRest.delayDurationMinutes"
        static let showTimeInMenuBar = "EyeRest.showTimeInMenuBar"
        static let playCompletionChime = "EyeRest.playCompletionChime"
        static let autoPauseFullScreen = "EyeRest.autoPauseFullScreen"
    }

    private let defaults: UserDefaults

    @Published var workIntervalMinutes: Int {
        didSet {
            let clamped = min(max(workIntervalMinutes, 1), 180)
            if clamped != workIntervalMinutes {
                workIntervalMinutes = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.workIntervalMinutes)
        }
    }

    @Published var breakDurationSeconds: Int {
        didSet {
            let clamped = min(max(breakDurationSeconds, 5), 300)
            if clamped != breakDurationSeconds {
                breakDurationSeconds = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.breakDurationSeconds)
        }
    }

    @Published var delayDurationMinutes: Int {
        didSet {
            let clamped = min(max(delayDurationMinutes, 1), 60)
            if clamped != delayDurationMinutes {
                delayDurationMinutes = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.delayDurationMinutes)
        }
    }

    @Published var showTimeInMenuBar: Bool {
        didSet {
            defaults.set(showTimeInMenuBar, forKey: Keys.showTimeInMenuBar)
        }
    }

    @Published var playCompletionChime: Bool {
        didSet {
            defaults.set(playCompletionChime, forKey: Keys.playCompletionChime)
        }
    }

    @Published var autoPauseFullScreen: Bool {
        didSet {
            defaults.set(autoPauseFullScreen, forKey: Keys.autoPauseFullScreen)
        }
    }

    @Published private(set) var launchAtLogin: Bool = false
    @Published var launchAtLoginError: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let savedWork = defaults.object(forKey: Keys.workIntervalMinutes) as? Int ?? 20
        let savedBreak = defaults.object(forKey: Keys.breakDurationSeconds) as? Int ?? 20
        let savedDelay = defaults.object(forKey: Keys.delayDurationMinutes) as? Int ?? Self.defaultDelayDurationMinutes
        let savedShowTime = defaults.object(forKey: Keys.showTimeInMenuBar) as? Bool ?? true
        let savedChime = defaults.object(forKey: Keys.playCompletionChime) as? Bool ?? true
        let savedFullScreen = defaults.object(forKey: Keys.autoPauseFullScreen) as? Bool ?? true

        self.workIntervalMinutes = min(max(savedWork, 1), 180)
        self.breakDurationSeconds = min(max(savedBreak, 5), 300)
        self.delayDurationMinutes = min(max(savedDelay, 1), 60)
        self.showTimeInMenuBar = savedShowTime
        self.playCompletionChime = savedChime
        self.autoPauseFullScreen = savedFullScreen

        refreshLaunchAtLoginStatus()
    }

    var workIntervalSeconds: Int {
        workIntervalMinutes * 60
    }

    var delayDurationSeconds: Int {
        delayDurationMinutes * 60
    }

    func refreshLaunchAtLoginStatus() {
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
            refreshLaunchAtLoginStatus()
        } catch {
            launchAtLoginError = "Requires installed .app bundle in /Applications."
            refreshLaunchAtLoginStatus()
        }
    }
}
