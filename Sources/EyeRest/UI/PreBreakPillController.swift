import AppKit
import SwiftUI

private final class NonActivatingPillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct PreBreakPillView: View {
    @ObservedObject var timerManager: TimerManager

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "eye.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)

            Text("Eye break in \(max(1, timerManager.displayedSeconds))s")
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .fixedSize()

            Divider()
                .frame(height: 14)

            Button("Delay \(timerManager.settings.delayDurationMinutes)m") {
                timerManager.delayBreak()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("Skip") {
                timerManager.skipBreak()
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            VisualEffectBackdrop(material: .hudWindow, blendingMode: .behindWindow)
                .clipShape(Capsule())
        )
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
    }
}

struct VisualEffectBackdrop: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
    }
}

@MainActor
final class PreBreakPillController {
    private var panel: NonActivatingPillPanel?
    private let timerManager: TimerManager

    init(timerManager: TimerManager) {
        self.timerManager = timerManager
    }

    func show() {
        guard panel == nil else { return }

        let hostingView = NSHostingView(rootView: PreBreakPillView(timerManager: timerManager))
        let fittingSize = hostingView.fittingSize
        let size = NSSize(
            width: max(290, fittingSize.width),
            height: max(38, fittingSize.height)
        )

        let targetScreen = activeScreen() ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen = targetScreen else { return }

        let finalOrigin = NSPoint(
            x: screen.visibleFrame.midX - (size.width / 2),
            y: screen.visibleFrame.maxY - size.height - 14
        )
        let startOrigin = NSPoint(x: finalOrigin.x, y: finalOrigin.y + 10)

        let panel = NonActivatingPillPanel(
            contentRect: NSRect(origin: startOrigin, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.alphaValue = 0

        hostingView.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hostingView
        panel.orderFrontRegardless()

        self.panel = panel

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1.0
            panel.animator().setFrameOrigin(finalOrigin)
        }
    }

    func hide() {
        guard let existingPanel = panel else { return }
        self.panel = nil

        let dismissOrigin = NSPoint(x: existingPanel.frame.origin.x, y: existingPanel.frame.origin.y + 8)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            existingPanel.animator().alphaValue = 0.0
            existingPanel.animator().setFrameOrigin(dismissOrigin)
        }, completionHandler: {
            Task { @MainActor in
                existingPanel.orderOut(nil)
                existingPanel.contentView = nil
            }
        })
    }

    private func activeScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
    }
}
