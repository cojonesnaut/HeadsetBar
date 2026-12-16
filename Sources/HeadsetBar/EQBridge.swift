import AppKit
import CoreAudio
import HBShared
import HS80Kit

/// App side of the driver-based EQ:
/// - sends EQ settings to the audio helper (which applies them to the audio it plays),
/// - moves the system output between the real headset and the "HS80 EQ" virtual device,
/// - installs/uninstalls the driver with an administrator prompt.
final class EQBridge {
    static let virtualDeviceUID = "local.headsetbar.eq.device"

    private var connection: xpc_connection_t?
    private var meter: OpaquePointer?
    /// The meter is asked for at most every 2 s: an older helper (driver update cancelled) or a
    /// missing driver never provides one, and asking on every lighting frame would be wasted work.
    private var nextMeterRequest = Date.distantPast
    private var lastSequence: UInt64 = 0
    private var lastAdvance = Date.distantPast
    private var smoothed: Double = 0
    private var peak: Double = 0.05

    // MARK: Audio level (for Audio Reactive lighting)

    /// Loudness of what's currently playing through the EQ device, 0...1, smoothed and
    /// auto-scaled so quiet and loud material both move the lights. 0 when nothing plays.
    /// Reads the helper's shared level meter (just a number, never the audio itself), so it
    /// costs no IPC per frame.
    func audioLevel() -> Double {
        guard let meter else {
            requestMeter()
            return 0
        }
        var sequence: UInt64 = 0
        let level = Double(hb_meter_level(meter, &sequence))
        if sequence != lastSequence {
            lastSequence = sequence
            lastAdvance = Date()
        }
        // No new level for a moment: the helper stopped playing.
        let raw = Date().timeIntervalSince(lastAdvance) < 0.15 ? level : 0
        peak = max(raw, peak * 0.997, 0.02)                     // slowly forget the loudest moment
        let target = min(raw / peak, 1)
        smoothed += (target - smoothed) * (target > smoothed ? 0.6 : 0.12)  // fast attack, gentle release
        return smoothed
    }

    private func requestMeter() {
        let now = Date()
        guard now >= nextMeterRequest else { return }
        nextMeterRequest = now.addingTimeInterval(2)
        guard driverInstalled else { return }
        let msg = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(msg, "op", "meter")
        xpc_connection_send_message_with_reply(helperConnection(), msg, .main) { [weak self] reply in
            guard let self else { return }
            guard xpc_get_type(reply) == XPC_TYPE_DICTIONARY,
                  let shm = xpc_dictionary_get_value(reply, "meter"), xpc_get_type(shm) == XPC_TYPE_SHMEM else { return }
            var addr: UnsafeMutableRawPointer?
            let size = xpc_shmem_map(shm, &addr)
            meter = hb_meter_from_mapping(addr, size)
        }
    }

    // MARK: Helper

    func send(_ eq: EQSettings) {
        let msg = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(msg, "op", "eq")
        xpc_dictionary_set_bool(msg, "enabled", eq.enabled)
        let gains = xpc_array_create(nil, 0)
        for g in eq.gains { xpc_array_append_value(gains, xpc_double_create(g)) }
        xpc_dictionary_set_value(msg, "gains", gains)
        xpc_connection_send_message(helperConnection(), msg)
    }

    private func helperConnection() -> xpc_connection_t {
        if let connection { return connection }
        let c = xpc_connection_create_mach_service(HB_SERVICE_NAME_STRING, .main, 0)
        xpc_connection_set_event_handler(c) { [weak self] event in
            if event === XPC_ERROR_CONNECTION_INVALID { self?.connection = nil }
            // Helper restarted: its meter is new, so map it again on next use.
            if event === XPC_ERROR_CONNECTION_INTERRUPTED || event === XPC_ERROR_CONNECTION_INVALID {
                self?.meter = nil
                self?.nextMeterRequest = .distantPast
            }
        }
        xpc_connection_activate(c)
        connection = c
        return c
    }

    // MARK: Devices

    var virtualDeviceID: AudioObjectID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var uid = Self.virtualDeviceUID as CFString
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let rc = withUnsafeMutablePointer(to: &uid) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                       UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        return rc == noErr && id != kAudioObjectUnknown ? id : nil
    }

    var driverInstalled: Bool { virtualDeviceID != nil }

    /// The installed driver or helper isn't the one bundled with this app: an app update left the
    /// previous version behind. False when nothing is installed.
    var driverOutdated: Bool {
        guard let bundled = Bundle.main.resourceURL?.appendingPathComponent("Driver").path else { return false }
        let fm = FileManager.default
        let installedDriver = "/Library/Audio/Plug-Ins/HAL/HeadsetBarAudio.driver"
        guard fm.fileExists(atPath: installedDriver) else { return false }
        let pairs = [
            ("\(bundled)/HeadsetBarAudio.driver/Contents/MacOS/HeadsetBarAudio", "\(installedDriver)/Contents/MacOS/HeadsetBarAudio"),
            ("\(bundled)/HeadsetBarAudio.driver/Contents/Info.plist", "\(installedDriver)/Contents/Info.plist"),
            ("\(bundled)/HeadsetBarAudioHelper", "/Library/Application Support/HeadsetBar/HeadsetBarAudioHelper"),
        ]
        return pairs.contains { new, old in fm.fileExists(atPath: new) && !fm.contentsEqual(atPath: new, andPath: old) }
    }

    var defaultOutput: AudioObjectID {
        get {
            var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                  mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var id = AudioObjectID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
            return id
        }
        set {
            var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                  mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var id = newValue
            AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                                       UInt32(MemoryLayout<AudioObjectID>.size), &id)
        }
    }

    var isRoutedThroughEQ: Bool { virtualDeviceID.map { defaultOutput == $0 } ?? false }

    /// Calls `handler` on main whenever the system output changes (by any app or Sound settings).
    func observeDefaultOutput(_ handler: @escaping () -> Void) {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { _, _ in handler() }
    }

    /// Sends system audio through the EQ device, keeping the same loudness: the headset goes
    /// to full hardware volume and the EQ device takes over the volume the headset had.
    func routeThroughEQ(headset: AudioObjectID) {
        guard let eqDevice = virtualDeviceID, defaultOutput != eqDevice else { return }
        if let (db, maxDB) = Self.volumeDB(headset) {
            Self.setVolumeDB(eqDevice, element: kAudioObjectPropertyElementMain, db - maxDB)
            Self.setHeadsetVolumeDB(headset, maxDB)
        }
        defaultOutput = eqDevice
    }

    /// Sends system audio straight to the headset again, carrying the volume back.
    func routeDirect(headset: AudioObjectID?) {
        guard let eqDevice = virtualDeviceID, defaultOutput == eqDevice else { return }
        if let headset {
            if let eqDB = Self.volumeDB(eqDevice, element: kAudioObjectPropertyElementMain)?.0,
               let (_, maxDB) = Self.volumeDB(headset) {
                Self.setHeadsetVolumeDB(headset, eqDB + maxDB)
            }
            defaultOutput = headset
        } else if let fallback = Self.firstRealOutput(excluding: eqDevice) {
            defaultOutput = fallback
        }
    }

    // MARK: Install

    /// Runs the bundled installer with an administrator prompt. Completion runs on main.
    /// `prompt` is shown in the administrator password dialog.
    func install(prompt: String? = nil, completion: @escaping (Result<Void, Error>) -> Void) {
        runPrivileged(script: "install.sh", arguments: [NSUserName()], prompt: prompt, completion: completion)
    }

    func uninstall(completion: @escaping (Result<Void, Error>) -> Void) {
        runPrivileged(script: "uninstall.sh", arguments: [], prompt: nil, completion: completion)
    }

    struct ScriptError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func runPrivileged(script: String, arguments: [String], prompt: String?,
                               completion: @escaping (Result<Void, Error>) -> Void) {
        guard let path = Bundle.main.resourceURL?.appendingPathComponent("Driver/\(script)").path,
              FileManager.default.fileExists(atPath: path) else {
            return completion(.failure(ScriptError(message: "The driver files are missing from the app.")))
        }
        func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        func appleScriptString(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let command = (["/bin/zsh", path] + arguments).map(shellQuote).joined(separator: " ")
        var source = "do shell script \(appleScriptString(command)) with administrator privileges"
        if let prompt { source += " with prompt \(appleScriptString(prompt))" }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = Pipe()
        process.terminationHandler = { p in
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                if p.terminationStatus == 0 {
                    completion(.success(()))
                } else if err.contains("-128") {
                    completion(.failure(ScriptError(message: "Cancelled.")))
                } else {
                    completion(.failure(ScriptError(message: err.trimmingCharacters(in: .whitespacesAndNewlines))))
                }
            }
        }
        do { try process.run() } catch { completion(.failure(error)) }
    }

    // MARK: CoreAudio helpers

    private static func address(_ sel: AudioObjectPropertySelector, _ el: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput, mElement: el)
    }

    /// Current dB and max dB of a device's output volume (first element that has one).
    private static func volumeDB(_ id: AudioObjectID, element: UInt32? = nil) -> (Float32, Float32)? {
        for el in element.map({ [$0] }) ?? [1, kAudioObjectPropertyElementMain] {
            var addr = address(kAudioDevicePropertyVolumeDecibels, el)
            var db: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &db) == noErr else { continue }
            var rAddr = address(kAudioDevicePropertyVolumeRangeDecibels, el)
            var range = AudioValueRange()
            var rSize = UInt32(MemoryLayout<AudioValueRange>.size)
            let maxDB = AudioObjectGetPropertyData(id, &rAddr, 0, nil, &rSize, &range) == noErr ? Float32(range.mMaximum) : 0
            return (db, maxDB)
        }
        return nil
    }

    private static func setVolumeDB(_ id: AudioObjectID, element: UInt32, _ db: Float32) {
        var addr = address(kAudioDevicePropertyVolumeDecibels, element)
        var v = db
        AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }

    /// The HS80 has per-channel volume (elements 1 and 2) and no main volume.
    private static func setHeadsetVolumeDB(_ id: AudioObjectID, _ db: Float32) {
        for el: UInt32 in [1, 2] { setVolumeDB(id, element: el, db) }
    }

    private static func firstRealOutput(excluding: AudioObjectID) -> AudioObjectID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
        return ids.first { id in
            guard id != excluding else { return false }
            var sAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                   mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            var sSize: UInt32 = 0
            AudioObjectGetPropertyDataSize(id, &sAddr, 0, nil, &sSize)
            return sSize > 0
        }
    }
}
