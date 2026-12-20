import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Global "right ⌘ + M" shortcut for muting the mic, from any app.
///
/// Carbon hotkeys can't tell the left and right ⌘ keys apart, so this uses an event tap, which
/// needs Accessibility access. Right ⌘M is swallowed (the front app doesn't also minimize);
/// left ⌘M is left alone.
final class MuteShortcut {
    /// Called on the main thread on each press. Return false to let the keystroke through
    /// to the front app instead (e.g. nothing to mute).
    var onPress: (() -> Bool)?
    /// Called on the main thread when Accessibility access is granted or taken away.
    var onTrustChange: ((Bool) -> Void)?

    private(set) var isTrusted = AXIsProcessTrusted()
    private var enabled = false
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var trustTimer: Timer?
    /// The M key-down was ours, so its key-up is too.
    private var swallowingKeyUp = false

    /// Device-dependent flag for the right ⌘ key (NX_DEVICERCMDKEYMASK in IOLLEvent.h).
    private static let rightCommandMask: UInt64 = 0x10
    private static let otherModifiers: CGEventFlags = [.maskShift, .maskAlternate, .maskControl]

    func setEnabled(_ on: Bool) {
        enabled = on
        update()
    }

    /// Shows the system prompt that sends the user to Privacy & Security → Accessibility.
    func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        update()
    }

    private func update() {
        refreshTrust()
        if enabled && isTrusted { startTap() } else { stopTap() }
        // Access is granted in System Settings, which doesn't tell us: check until it is
        // (and afterwards, in case it's taken away again).
        if enabled, trustTimer == nil {
            let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.update() }
            RunLoop.main.add(timer, forMode: .common)
            trustTimer = timer
        } else if !enabled {
            trustTimer?.invalidate()
            trustTimer = nil
        }
    }

    private func refreshTrust() {
        let trusted = AXIsProcessTrusted()
        guard trusted != isTrusted else { return }
        isTrusted = trusted
        if !trusted { stopTap() }  // a tap left behind would stop seeing keys anyway
        onTrustChange?(trusted)
    }

    private func startTap() {
        guard tap == nil else {
            if let tap, !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let me = Unmanaged<MuteShortcut>.fromOpaque(refcon).takeUnretainedValue()
                return me.handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            NSLog("HeadsetBar: couldn't create the mute shortcut event tap")
            return
        }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        runLoopSource = source
    }

    private func stopTap() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        runLoopSource = nil
        swallowingKeyUp = false
    }

    /// Runs on the main thread (the tap's run loop source is on the main run loop).
    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        case .keyDown, .keyUp:
            break
        default:
            return Unmanaged.passUnretained(event)
        }
        guard event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_M) else {
            return Unmanaged.passUnretained(event)
        }
        if type == .keyUp {
            guard swallowingKeyUp else { return Unmanaged.passUnretained(event) }
            swallowingKeyUp = false
            return nil
        }
        let flags = event.flags
        guard flags.contains(.maskCommand),
              flags.rawValue & Self.rightCommandMask != 0,
              flags.isDisjoint(with: Self.otherModifiers) else {
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            // Holding the keys down: one toggle per press.
            return swallowingKeyUp ? nil : Unmanaged.passUnretained(event)
        }
        guard onPress?() ?? false else { return Unmanaged.passUnretained(event) }
        swallowingKeyUp = true
        return nil
    }
}
