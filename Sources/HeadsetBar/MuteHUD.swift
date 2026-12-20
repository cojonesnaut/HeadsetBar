import AppKit
import SwiftUI

/// A short-lived popup in the middle of the screen saying the mic was muted or unmuted,
/// like the system's volume popup. Shown over every app and Space, never takes focus or clicks.
final class MuteHUD {
    private static let size = NSSize(width: 200, height: 200)
    private static let holdTime: TimeInterval = 1.2

    private var panel: NSPanel?
    private var hosting: NSHostingView<MuteHUDView>?
    private var hideWork: DispatchWorkItem?
    /// Bumped on every show, so a fade-out that finishes after a newer show leaves it up.
    private var generation = 0

    func show(muted: Bool) {
        let panel = panel ?? makePanel()
        hosting?.rootView = MuteHUDView(muted: muted)

        // The screen you're working on: the one with the mouse pointer.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let frame = screen?.frame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - Self.size.width / 2, y: frame.midY - Self.size.height / 2))
        }

        hideWork?.cancel()
        generation += 1
        let shown = generation
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 1
        }

        // Pressing again while it's up just swaps the content and restarts the timer.
        let work = DispatchWorkItem { [weak self, weak panel] in
            guard let panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.35
                panel.animator().alphaValue = 0
            }, completionHandler: {
                guard self?.generation == shown else { return }  // shown again meanwhile
                panel.orderOut(nil)
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdTime, execute: work)

        // VoiceOver doesn't read windows that never take focus: say it out loud too.
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: MuteHUDView.title(muted: muted),
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver  // above full-screen apps and the menu bar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: MuteHUDView(muted: false))
        hosting.frame = NSRect(origin: .zero, size: Self.size)
        panel.contentView = hosting
        self.panel = panel
        self.hosting = hosting
        return panel
    }
}

private struct MuteHUDView: View {
    let muted: Bool

    static func title(muted: Bool) -> String { muted ? "Microphone Muted" : "Microphone On" }

    var body: some View {
        // Icon only; the title is still announced to VoiceOver (see MuteHUD.show).
        Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
            .font(.system(size: 80, weight: .medium))
            .foregroundStyle(muted ? Color.red : Color.primary)
            .frame(width: 200, height: 200)
            .glassEffect(.regular, in: .rect(cornerRadius: 36))
            .accessibilityLabel(Self.title(muted: muted))
    }
}
