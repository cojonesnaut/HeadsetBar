import Foundation
import IOKit.hid
import HS80Kit

// hs80ctl — test the headset without the app.
//   hs80ctl status
//   hs80ctl color R G B        (0-255)
//   hs80ctl rainbow SECONDS
//   hs80ctl release            (hand lighting back to the headset)
//   hs80ctl sidetone on|off|0-100
//   hs80ctl mic 0-100 | mute | unmute

let args = Array(CommandLine.arguments.dropFirst())
let hid = HeadsetHID()
let audio = HeadsetAudio()

// Let the HID manager deliver its matching callbacks.
let deadline = Date().addingTimeInterval(2)
while !hid.isConnected && Date() < deadline { CFRunLoopRunInMode(.defaultMode, 0.05, false) }

func pct(_ v: Double?) -> String { v.map { "\(Int(($0 * 100).rounded()))%" } ?? "n/a" }
func fail(_ msg: String) -> Never { FileHandle.standardError.write(Data((msg + "\n").utf8)); exit(1) }
func needHID() { if !hid.isConnected { fail("Headset HID interface not found") } }
func needAudio() { if !audio.isConnected { fail("Headset audio device not found") } }

switch args.first ?? "status" {
case "status":
    print("HID (lighting):", hid.isConnected ? "connected" : "not found")
    print("Audio device:  ", audio.deviceID.map { "id \($0)" } ?? "not found")
    print("Mic level:     ", pct(audio.micLevel), audio.micMuted == true ? "(muted)" : "")
    print("Sidetone:      ", pct(audio.sidetoneLevel), audio.sidetoneLevel == 0 ? "(off)" : "")
case "color":
    needHID()
    guard args.count == 4, let r = Double(args[1]), let g = Double(args[2]), let b = Double(args[3]) else { fail("usage: color R G B") }
    hid.setColor(red: r / 255, green: g / 255, blue: b / 255)
    print("color set")
case "rainbow":
    needHID()
    let secs = Double(args.dropFirst().first ?? "5") ?? 5
    var s = LightingSettings(); s.mode = .cycle; s.speed = 1
    let start = Date()
    while Date().timeIntervalSince(start) < secs {
        let c = s.frame(at: Date().timeIntervalSince(start))
        hid.setColor(red: c.r, green: c.g, blue: c.b)
        CFRunLoopRunInMode(.defaultMode, 1.0 / 30, false)
    }
case "release":
    needHID(); hid.release(); print("released")
case "sidetone":
    needAudio()
    switch args.dropFirst().first {
    case "on": audio.setSidetone(level: 0.5)
    case "off": audio.setSidetone(level: nil)
    case let v?: guard let n = Double(v) else { fail("usage: sidetone on|off|0-100") }; audio.setSidetone(level: n / 100)
    case nil: fail("usage: sidetone on|off|0-100")
    }
    print("Sidetone:", pct(audio.sidetoneLevel), audio.sidetoneLevel == 0 ? "(off)" : "")
case "mic":
    needAudio()
    switch args.dropFirst().first {
    case "mute": audio.setMicMuted(true)
    case "unmute": audio.setMicMuted(false)
    case let v?: guard let n = Double(v) else { fail("usage: mic 0-100|mute|unmute") }; audio.setMicLevel(n / 100)
    case nil: fail("usage: mic 0-100|mute|unmute")
    }
    print("Mic:", pct(audio.micLevel), audio.micMuted == true ? "(muted)" : "")
case "watch":
    // Print every input report the headset sends, plus macOS mic-mute changes, for N seconds.
    let secs = Double(args.dropFirst().first ?? "30") ?? 30
    let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: 0x1B1C, kIOHIDProductIDKey: 0x0A88] as CFDictionary)
    IOHIDManagerRegisterInputReportCallback(mgr, { _, _, _, type, id, report, len in
        let bytes = (0..<len).map { String(format: "%02x", report[$0]) }.joined(separator: " ")
        print(String(format: "%.3f", Date().timeIntervalSince1970), "HID report id=\(String(format: "%02x", id)):", bytes)
        fflush(stdout)
    }, nil)
    IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    let rc = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
    print("watching for \(Int(secs)) s (open rc=\(String(format: "0x%x", rc)))"); fflush(stdout)
    var lastMute = audio.micMuted
    let end = Date().addingTimeInterval(secs)
    while Date() < end {
        CFRunLoopRunInMode(.defaultMode, 0.1, false)
        let m = audio.micMuted
        if m != lastMute {
            print(String(format: "%.3f", Date().timeIntervalSince1970), "macOS mic mute ->", m == true ? "MUTED" : "unmuted")
            fflush(stdout)
            lastMute = m
        }
    }
default:
    fail("unknown command")
}
