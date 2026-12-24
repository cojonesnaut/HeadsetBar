import AppKit
import Combine
import SwiftUI

/// Menu bar icon plus a standard popover. On macOS 26+ popovers get Liquid Glass,
/// rounded corners and the arrow pointing at the icon automatically.
final class StatusPanelController: NSObject, NSPopoverDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let model: AppModel
    private let presetManager: PresetManagerWindowController
    private var muteObserver: AnyCancellable?
    private let muteHUD = MuteHUD()

    init(model: AppModel) {
        self.model = model
        presetManager = PresetManagerWindowController(model: model)
        super.init()
        model.onOpenPresetManager = { [weak self] id in
            self?.popover.performClose(nil)
            self?.presetManager.show(editing: id)
        }

        let host = NSHostingController(rootView: PanelView(model: model))
        host.sizingOptions = .preferredContentSize  // popover follows the content's size (tabs differ in height)
        popover.contentViewController = host
        popover.hasFullSizeContent = true            // the content's tint reaches under the arrow
        popover.behavior = .transient                // closes on outside click or Escape
        popover.animates = true
        popover.delegate = self

        if let button = statusItem.button {
            button.image = Self.menuBarIcon(muted: model.micMuted)
            button.target = self
            button.action = #selector(toggle)
        }
        // Swap to the red muted-mic icon whenever the mic is muted (panel or headset button).
        muteObserver = model.$micMuted
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] muted in self?.updateIcon(muted: muted) }
        model.onMuteToggled = { [weak self] muted in self?.muteHUD.show(muted: muted) }
        // `--show-mute-hud` shows the muted popup, then the unmuted one (for screenshots/debugging).
        if CommandLine.arguments.contains("--show-mute-hud") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.muteHUD.show(muted: true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.muteHUD.show(muted: false) }
        }
        // `--show-panel` opens the popover at launch (handy for screenshots/debugging).
        if CommandLine.arguments.contains("--show-panel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.toggle() }
        }
        // `--enable-login-item` turns on Open at Login (same as the panel's button).
        if CommandLine.arguments.contains("--enable-login-item") {
            model.setLaunchAtLogin(true)
        }
        // `--show-presets` opens the Manage Presets window at launch.
        if CommandLine.arguments.contains("--show-presets") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.presetManager.show(editing: model.settings.eq.customPresets.first?.id)
            }
        }
    }

    /// Menu bar icon: a ring with the headset inside, or, while the mic is muted, the same ring
    /// with a crossed-out mic, both in red.
    /// The normal icon is a monochrome template so macOS tints it like every other menu bar
    /// icon; the muted one keeps its red. Proportions follow Icon/render_layers.swift.
    private static func menuBarIcon(muted: Bool) -> NSImage {
        let side: CGFloat = 18
        let color: NSColor = muted ? .systemRed : .black
        let symbol = muted ? "mic.slash.fill" : "headphones"
        let pointSize: CGFloat = muted ? 9.5 : 10.5
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            color.set()
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 1.2, dy: 1.2))
            ring.lineWidth = 1.4
            ring.stroke()
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .bold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
            if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let s = glyph.size
                glyph.draw(in: NSRect(x: ((side - s.width) / 2).rounded(), y: ((side - s.height) / 2).rounded(),
                                      width: s.width, height: s.height))
            }
            return true
        }
        image.isTemplate = !muted
        image.accessibilityDescription = muted ? "HeadsetBar – microphone muted" : "HeadsetBar"
        return image
    }

    private func updateIcon(muted: Bool) {
        statusItem.button?.image = Self.menuBarIcon(muted: muted)
    }

    @objc private func toggle() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            model.refreshFromDevice()
            NSApp.activate()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            button.highlight(true)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        statusItem.button?.highlight(false)
    }
}
