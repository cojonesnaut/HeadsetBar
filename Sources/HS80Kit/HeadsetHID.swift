import Foundation
import IOKit.hid

/// HID protocol of the Corsair HS80 RGB USB (1b1c:0a88), as observed from iCUE.
///
/// All reports are 16-byte output reports whose first byte is the report ID.
/// - `C8 01` puts the headset under software control; `C8 00` hands lighting back to the headset.
/// - `CB n (led, level)×n` sets LED channels. Channels: 0x1C red, 0x16 green, 0x17 blue. Levels 0...0x54.
enum HS80Protocol {
    static let vendorID = 0x1B1C
    static let productID = 0x0A88
    static let vendorUsagePage = 0xFFC5

    static let ledRed: UInt8 = 0x1C
    static let ledGreen: UInt8 = 0x16
    static let ledBlue: UInt8 = 0x17
    static let maxLevel: UInt8 = 0x54

    static func softwareControl(_ on: Bool) -> [UInt8] { report(0xC8, [on ? 0x01 : 0x00]) }

    static func leds(_ pairs: [(UInt8, UInt8)]) -> [UInt8] {
        report(0xCB, [UInt8(pairs.count)] + pairs.flatMap { [$0.0, $0.1] })
    }

    static func report(_ id: UInt8, _ payload: [UInt8]) -> [UInt8] {
        var bytes = [id] + payload
        bytes += [UInt8](repeating: 0, count: max(0, 16 - bytes.count))
        return bytes
    }
}

/// Finds the headset, keeps track of plug/unplug, and sends lighting commands.
/// Must be used from the main thread (callbacks are delivered on the main run loop).
public final class HeadsetHID {
    public var onConnectionChange: ((Bool) -> Void)?
    public var isConnected: Bool { device != nil }

    private let manager: IOHIDManager
    private var device: IOHIDDevice?
    private var lastLevels: [UInt8: UInt8] = [:]
    private var muteButtonDown = false

    /// Called when the headset's mic mute button is pressed. The headset doesn't mute itself:
    /// it only reports the press (input report 0x64, byte 1 bit 0x02 while held), and the
    /// software is expected to toggle the microphone.
    public var onMuteButton: (() -> Void)?

    public init() {
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [
            kIOHIDVendorIDKey: HS80Protocol.vendorID,
            kIOHIDProductIDKey: HS80Protocol.productID,
            kIOHIDDeviceUsagePageKey: HS80Protocol.vendorUsagePage,
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, dev in
            Unmanaged<HeadsetHID>.fromOpaque(ctx!).takeUnretainedValue().attach(dev)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, dev in
            Unmanaged<HeadsetHID>.fromOpaque(ctx!).takeUnretainedValue().detach(dev)
        }, ctx)
        IOHIDManagerRegisterInputReportCallback(manager, { ctx, _, sender, _, id, report, length in
            Unmanaged<HeadsetHID>.fromOpaque(ctx!).takeUnretainedValue()
                .handleInput(sender: sender, id: id, report: report, length: length)
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private func handleInput(sender: UnsafeMutableRawPointer?, id: UInt32, report: UnsafeMutablePointer<UInt8>, length: CFIndex) {
        // The headset shows up as duplicate interfaces; only listen to the one we drive.
        guard let device, let sender, Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue() == device,
              id == 0x64, length >= 2 else { return }
        let down = report[1] & 0x02 != 0
        if down && !muteButtonDown { onMuteButton?() }  // act on press, not release
        muteButtonDown = down
    }

    /// Re-takes control and forgets cached LED state (after wake or reconnect).
    public func resync() {
        lastLevels.removeAll()
        if device != nil { send(HS80Protocol.softwareControl(true)) }
    }

    /// Hands lighting back to the headset's built-in behaviour.
    public func release() {
        if device != nil { send(HS80Protocol.softwareControl(false)) }
        lastLevels.removeAll()
    }

    /// Sets the logo color. Components are 0...1; only changed channels are sent.
    public func setColor(red: Double, green: Double, blue: Double) {
        guard device != nil else { return }
        let wanted: [(UInt8, Double)] = [(HS80Protocol.ledRed, red), (HS80Protocol.ledGreen, green), (HS80Protocol.ledBlue, blue)]
        let changed = wanted.compactMap { led, v -> (UInt8, UInt8)? in
            let level = UInt8((min(max(v, 0), 1) * Double(HS80Protocol.maxLevel)).rounded())
            return lastLevels[led] == level ? nil : (led, level)
        }
        guard !changed.isEmpty else { return }
        if send(HS80Protocol.leds(changed)) {
            for (led, level) in changed { lastLevels[led] = level }
        }
    }

    @discardableResult
    private func send(_ report: [UInt8]) -> Bool {
        guard let device else { return false }
        let rc = report.withUnsafeBufferPointer {
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(report[0]), $0.baseAddress!, $0.count)
        }
        return rc == kIOReturnSuccess
    }

    private func attach(_ dev: IOHIDDevice) {
        guard device == nil else { return }  // the headset exposes duplicate interfaces; use the first
        device = dev
        resync()
        onConnectionChange?(true)
    }

    private func detach(_ dev: IOHIDDevice) {
        guard dev == device else { return }
        device = nil
        lastLevels.removeAll()
        // Fall back to another matching interface if one is still present.
        if let others = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, let next = others.first(where: { $0 != dev }) {
            attach(next)
        } else {
            onConnectionChange?(false)
        }
    }
}
