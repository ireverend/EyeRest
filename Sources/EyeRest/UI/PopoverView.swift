import AppKit
import SwiftUI

@MainActor
final class PopoverUIState: ObservableObject {
    @Published var showingSettings = false
    @Published var isUsingCustomWorkInterval = false
}

struct PopoverView: View {
    @ObservedObject var engine: EyeRestTimerEngine
    @ObservedObject var settings: SettingsStore
    @ObservedObject var uiState: PopoverUIState
    let onTakeBreakNow: () -> Void
    let onQuit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if uiState.showingSettings {
                settingsContent
            } else {
                timerContent
            }
        }
        .frame(width: 296)
        .onAppear {
            uiState.isUsingCustomWorkInterval = !SettingsStore.workIntervalPresets.contains(settings.workIntervalMinutes)
            settings.refreshLaunchAtLoginStatus()
        }
    }

    // MARK: - Main Timer View

    private var timerContent: some View {
        VStack(spacing: 14) {
            // Header
            HStack(alignment: .center) {
                HStack(spacing: 6) {
                    Image(systemName: engine.state.isActiveIcon ? "eye.fill" : "eye.slash")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(statusColor)
                    Text("EyeRest")
                        .font(.system(size: 14, weight: .semibold))
                }

                Spacer()

                statusBadge
            }

            // Countdown Card
            VStack(spacing: 8) {
                Text(engine.state == .onBreak ? "\(engine.breakRemainingSeconds)s" : engine.formattedWorkCountdown)
                    .font(.system(size: 40, weight: .light, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)

                ProgressView(value: engine.state == .onBreak ? engine.breakProgress : engine.workProgress)
                    .progressViewStyle(.linear)
                    .tint(statusColor)

                Text(subtitleText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )

            // Primary Controls
            VStack(spacing: 8) {
                Button {
                    engine.toggleStartPause()
                } label: {
                    Label(startPauseTitle, systemImage: startPauseIcon)
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                }
                .buttonStyle(PrimaryActionButtonStyle(isDisabled: engine.state == .onBreak))
                .disabled(engine.state == .onBreak)

                HStack(spacing: 8) {
                    Button {
                        onTakeBreakNow()
                    } label: {
                        Label("Take Break Now", systemImage: "sparkles")
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(engine.state == .onBreak)

                    Button {
                        engine.resetTimer()
                    } label: {
                        Label("Reset", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
            }

            Divider()

            // Footer
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        uiState.showingSettings = true
                    }
                } label: {
                    Label("Settings", systemImage: "gearshape")
                        .font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)

                Spacer()

                Button("Quit") {
                    onQuit()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
    }

    // MARK: - Settings View

    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                Text("Settings")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Done") {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        uiState.showingSettings = false
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Divider()

            // Work Interval
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Work Interval")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text("\(settings.workIntervalMinutes) min")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                HStack(spacing: 5) {
                    ForEach(SettingsStore.workIntervalPresets, id: \.self) { minutes in
                        let isSelected = !uiState.isUsingCustomWorkInterval && settings.workIntervalMinutes == minutes
                        PresetChip(title: "\(minutes)m", isSelected: isSelected) {
                            uiState.isUsingCustomWorkInterval = false
                            settings.workIntervalMinutes = minutes
                        }
                    }

                    PresetChip(title: "Custom", isSelected: uiState.isUsingCustomWorkInterval) {
                        uiState.isUsingCustomWorkInterval = true
                    }
                }

                if uiState.isUsingCustomWorkInterval {
                    HStack {
                        Text("Custom minutes:")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Stepper(
                            value: $settings.workIntervalMinutes,
                            in: 1...180,
                            step: 1
                        ) {
                            Text("\(settings.workIntervalMinutes) min")
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .frame(minWidth: 46, alignment: .trailing)
                        }
                        .controlSize(.small)
                    }
                    .padding(.top, 2)
                }
            }

            // Break Duration
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Break Duration")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text("\(settings.breakDurationSeconds) sec")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                HStack(spacing: 5) {
                    ForEach(SettingsStore.breakDurationPresets, id: \.self) { seconds in
                        PresetChip(
                            title: "\(seconds)s",
                            isSelected: settings.breakDurationSeconds == seconds
                        ) {
                            settings.breakDurationSeconds = seconds
                        }
                    }
                }
            }

            // Delay Duration
            HStack {
                Text("Delay Duration")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Stepper(
                    value: $settings.delayDurationMinutes,
                    in: 1...30,
                    step: 1
                ) {
                    Text("\(settings.delayDurationMinutes) min")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .controlSize(.small)
            }

            Divider()

            // Behavior Toggles
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Show Time in Menu Bar", isOn: $settings.showTimeInMenuBar)
                Toggle("Auto-pause in Full-Screen", isOn: $settings.autoPauseFullScreen)
                Toggle("Play completion chime", isOn: $settings.playCompletionChime)
                Toggle("Launch at Login", isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { settings.setLaunchAtLogin($0) }
                ))

                if let error = settings.launchAtLoginError {
                    Text(error)
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(size: 12))
            .toggleStyle(.switch)
            .controlSize(.small)

            Divider()

            HStack {
                Text("Copyright © 2026 ireverend")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Quit") {
                    onQuit()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
    }

    // MARK: - Helpers

    private var statusBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)
            Text(engine.state.shortStatusLabel)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(statusColor)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(statusColor.opacity(0.12))
        )
    }

    private var statusColor: Color {
        switch engine.state {
        case .running, .preBreakWarning, .onBreak:
            return .green
        case .paused:
            return .orange
        case .autoPaused:
            return Color(nsColor: .systemGray)
        }
    }

    private var startPauseTitle: String {
        switch engine.state {
        case .paused, .autoPaused:
            return "Start"
        case .running, .preBreakWarning, .onBreak:
            return "Pause"
        }
    }

    private var startPauseIcon: String {
        switch engine.state {
        case .paused, .autoPaused:
            return "play.fill"
        case .running, .preBreakWarning, .onBreak:
            return "pause.fill"
        }
    }

    private var subtitleText: String {
        switch engine.state {
        case .running:
            return "Next break: \(settings.breakDurationSeconds)s · Look 20 feet away"
        case .preBreakWarning:
            return "Break starting in \(max(1, engine.remainingSeconds))s"
        case .onBreak:
            return "Look 20 feet away"
        case .paused:
            return "Timer paused"
        case .autoPaused(let reason):
            return "Auto-paused: \(reason.label)"
        }
    }
}

private enum NeutralPalette {
    static let primaryFill = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? NSColor(white: 0.34, alpha: 1.0) : NSColor(white: 0.24, alpha: 1.0)
    })

    static let primaryFillPressed = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? NSColor(white: 0.43, alpha: 1.0) : NSColor(white: 0.33, alpha: 1.0)
    })

    static let primaryBorder = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? NSColor(white: 1.0, alpha: 0.16) : NSColor(white: 0.0, alpha: 0.14)
    })

    static let chipSelectedFill = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? NSColor(white: 0.36, alpha: 1.0) : NSColor(white: 0.26, alpha: 1.0)
    })
}

private struct PrimaryActionButtonStyle: ButtonStyle {
    let isDisabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.white.opacity(isDisabled ? 0.55 : 1.0))
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(configuration.isPressed ? NeutralPalette.primaryFillPressed : NeutralPalette.primaryFill)
                    .opacity(isDisabled ? 0.45 : 1.0)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(NeutralPalette.primaryBorder, lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

private struct PresetChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? NeutralPalette.chipSelectedFill : Color.primary.opacity(0.08))
                )
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
