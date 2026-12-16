// HeadsetBarAudioHelper — background service installed with the HeadsetBar audio driver.
//
// - Vends the Mach service "local.headsetbar.audio" (via its LaunchDaemon plist).
// - Gives the driver a shared-memory ring; the driver writes everything apps play to the
//   "HS80 EQ (HeadsetBar)" device into it. Only the driver (Apple's Core Audio driver service,
//   running as _coreaudiod) can get the ring; the HeadsetBar app gets just a loudness meter.
// - Reads the ring, applies the EQ, and plays the result on the real HS80 (output only:
//   no audio is ever captured or recorded).
// - Receives EQ settings from the HeadsetBar app and remembers them across restarts.

import AudioToolbox
import CoreAudio
import Foundation
import HBShared
import HS80Kit
import os

let log = Logger(subsystem: "local.headsetbar.helper", category: "helper")
let sampleRate = 48000.0
let ringFrames: UInt32 = 16384
let targetLatency: UInt32 = 1024  // ~21 ms cushion between driver and headset

// MARK: - Settings persisted for the next start

struct HelperSettings: Codable, Equatable {
    var enabled = false
    var gains = Array(repeating: 0.0, count: EQSettings.frequencies.count)
}

let settingsURL: URL = {
    let home = String(cString: getpwuid(getuid()).pointee.pw_dir)
    return URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/HeadsetBar/helper-eq.json")
}()

func loadSettings() -> HelperSettings {
    (try? Data(contentsOf: settingsURL)).flatMap { try? JSONDecoder().decode(HelperSettings.self, from: $0) } ?? HelperSettings()
}

func saveSettings(_ s: HelperSettings) {
    try? FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? JSONEncoder().encode(s).write(to: settingsURL, options: .atomic)
}

// MARK: - Player: ring → EQ → headset

final class Player {
    let ring: OpaquePointer
    let meter: OpaquePointer
    let eq = EQProcessor(sampleRate: sampleRate)
    private let reader = UnsafeMutablePointer<HBReader>.allocate(capacity: 1)
    private var unit: AudioUnit?
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var driverRunning = false
    private var stopWork: DispatchWorkItem?
    private lazy var aliveListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.reconcile() }

    init(ring: OpaquePointer, meter: OpaquePointer) {
        self.ring = ring
        self.meter = meter
        reader.initialize(to: HBReader())
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            self?.reconcile()
        }
    }

    /// The driver started or stopped receiving audio.
    func setDriverRunning(_ running: Bool) {
        driverRunning = running
        stopWork?.cancel()
        if running {
            reconcile()
        } else {
            // Keep the headset stream open briefly so short gaps (track changes) don't click.
            let work = DispatchWorkItem { [weak self] in self?.reconcile() }
            stopWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
        }
    }

    /// Start, stop or retarget output so it matches "driver running" + "headset present".
    func reconcile() {
        let headset = HeadsetAudio.findHeadset() ?? AudioObjectID(kAudioObjectUnknown)
        let shouldRun = driverRunning && headset != kAudioObjectUnknown && Self.isAlive(headset)
        // Also restart if the output unit has wandered off the headset (see `currentDeviceChanged`).
        if !shouldRun || headset != deviceID || !unitIsOnHeadset { stopOutput() }
        if shouldRun && unit == nil { startOutput(device: headset) }
    }

    /// True while the output unit really plays to the headset it was started on.
    ///
    /// When the device an output unit plays to goes away (sleep, USB reconnect, coreaudiod
    /// restarting), the unit can fall back to the system default output. That is usually the
    /// "HS80 EQ" device itself, so the helper would play its own output back into the driver:
    /// a feedback loop that turns everything into a buzzy, smeared mess (and can grow louder).
    private var unitIsOnHeadset: Bool {
        guard let unit else { return true }
        var current = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let rc = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &current, &size)
        return rc == noErr && current == deviceID
    }

    /// The output unit switched devices on its own: stop it right away, then start again on the headset.
    fileprivate func currentDeviceChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !unitIsOnHeadset else { return }
            log.error("output left the headset; restarting it")
            stopOutput()
            reconcile()
        }
    }

    private static func isAlive(_ device: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &alive) == noErr && alive != 0
    }

    private static let aliveAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    private func startOutput(device: AudioObjectID) {
        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let comp = AudioComponentFindNext(nil, &desc) else { return }
        var au: AudioUnit?
        guard AudioComponentInstanceNew(comp, &au) == noErr, let au else { return }

        var off: UInt32 = 0, on: UInt32 = 1
        let u32 = UInt32(MemoryLayout<UInt32>.size)
        AudioUnitSetProperty(au, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &off, u32)  // never use the mic
        AudioUnitSetProperty(au, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &on, u32)
        var dev = device
        AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev,
                             UInt32(MemoryLayout<AudioObjectID>.size))
        var fmt = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &fmt,
                             UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
        var cb = AURenderCallbackStruct(inputProc: renderCallback, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        AudioUnitSetProperty(au, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb,
                             UInt32(MemoryLayout<AURenderCallbackStruct>.size))

        // Never play anywhere but the headset we asked for.
        var current = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioUnitGetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &current, &size) == noErr,
              current == device else {
            log.error("output unit didn't take device \(device)")
            AudioComponentInstanceDispose(au)
            return
        }
        AudioUnitAddPropertyListener(au, kAudioOutputUnitProperty_CurrentDevice, { refCon, _, _, _, _ in
            Unmanaged<Player>.fromOpaque(refCon).takeUnretainedValue().currentDeviceChanged()
        }, Unmanaged.passUnretained(self).toOpaque())

        reader.pointee = HBReader()
        guard AudioUnitInitialize(au) == noErr, AudioOutputUnitStart(au) == noErr else {
            log.error("couldn't start output on device \(device)")
            AudioComponentInstanceDispose(au)
            return
        }
        unit = au
        deviceID = device
        var aliveAddr = Self.aliveAddress
        AudioObjectAddPropertyListenerBlock(device, &aliveAddr, .main, aliveListener)
        log.info("playing to headset (device \(device))")
    }

    private func stopOutput() {
        guard let au = unit else { return }
        AudioOutputUnitStop(au)
        AudioUnitUninitialize(au)
        AudioComponentInstanceDispose(au)
        var aliveAddr = Self.aliveAddress
        AudioObjectRemovePropertyListenerBlock(deviceID, &aliveAddr, .main, aliveListener)
        unit = nil
        deviceID = AudioObjectID(kAudioObjectUnknown)
        log.info("stopped headset output")
    }

    fileprivate func render(frames: UInt32, buffers: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        let abl = UnsafeMutableAudioBufferListPointer(buffers)
        guard abl.count >= 2,
              let l = abl[0].mData?.assumingMemoryBound(to: Float.self),
              let r = abl[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
        hb_ring_read(ring, reader, l, r, frames, targetLatency)
        hb_meter_update(meter, l, r, frames)
        eq.process(left: l, right: r, frames: Int(frames))
        return noErr
    }
}

private let renderCallback: AURenderCallback = { refCon, _, _, _, frames, ioData in
    guard let ioData else { return noErr }
    return Unmanaged<Player>.fromOpaque(refCon).takeUnretainedValue().render(frames: frames, buffers: ioData)
}

// MARK: - Service

var ringBytes = 0
guard let ringPtr = hb_ring_create(ringFrames, UInt32(sampleRate), &ringBytes) else {
    log.fault("couldn't allocate the audio ring")
    exit(1)
}
let shmem = xpc_shmem_create(UnsafeMutableRawPointer(ringPtr), ringBytes)
var meterBytes = 0
guard let meterPtr = hb_meter_create(&meterBytes) else {
    log.fault("couldn't allocate the level meter")
    exit(1)
}
let meterShmem = xpc_shmem_create(UnsafeMutableRawPointer(meterPtr), meterBytes)
let player = Player(ring: ringPtr, meter: meterPtr)
/// The EQ settings, and saving them for the next start. Dragging an EQ slider sends many
/// updates a second, so the file is written once, a second after the last change, and only
/// if something changed.
final class SettingsStore {
    private(set) var current = loadSettings()
    private lazy var saved = current
    private var pendingSave: DispatchWorkItem?

    func update(_ new: HelperSettings) {
        current = new
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard current != saved else { return }
        saveSettings(current)
        saved = current
    }
}

let store = SettingsStore()
player.eq.update(enabled: store.current.enabled, gains: store.current.gains)

// launchd stops the helper with SIGTERM (driver update, uninstall, logout): save a pending change first.
signal(SIGTERM, SIG_IGN)
let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termSource.setEventHandler { [store] in
    store.flush()
    exit(0)
}
termSource.resume()

// MARK: - Who may talk to the helper

/// The driver: loaded by coreaudiod into Apple's Core Audio driver service, which runs as
/// _coreaudiod. Only it gets the audio ring and may report I/O start/stop.
/// The app: runs as the same user as this helper. It may change the EQ and read the meter.
/// Anyone else is disconnected.
enum Peer { case driver, app }

let coreaudiodUID: uid_t? = getpwnam("_coreaudiod").map { $0.pointee.pw_uid }

/// Refusals are logged, but only the first few: a program that keeps asking mustn't fill the log (and the disk).
var refusalsLogged = 0
func logRefusal(_ message: String) {
    guard refusalsLogged < 10 else { return }
    refusalsLogged += 1
    log.error("\(message, privacy: .public)\(refusalsLogged == 10 ? " (further refusals not logged)" : "", privacy: .public)")
}

func handle(_ message: xpc_object_t, from peer: xpc_connection_t, role: Peer) {
    guard xpc_get_type(message) == XPC_TYPE_DICTIONARY, let opPtr = xpc_dictionary_get_string(message, "op") else { return }
    let reply = xpc_dictionary_create_reply(message)
    switch (String(cString: opPtr), role) {
    case ("hello", .driver):  // driver asks for the ring
        if let reply { xpc_dictionary_set_value(reply, "ring", shmem) }
    case ("io", .driver):
        player.setDriverRunning(xpc_dictionary_get_bool(message, "running"))
    case ("meter", .app):  // loudness for Audio Reactive lighting
        if let reply { xpc_dictionary_set_value(reply, "meter", meterShmem) }
    case ("eq", .app):
        guard let gainsObj = xpc_dictionary_get_value(message, "gains"),
              xpc_get_type(gainsObj) == XPC_TYPE_ARRAY, xpc_array_get_count(gainsObj) == EQSettings.frequencies.count else { break }
        var new = HelperSettings()
        new.enabled = xpc_dictionary_get_bool(message, "enabled")
        new.gains = (0..<xpc_array_get_count(gainsObj)).map { min(max(xpc_array_get_double(gainsObj, $0), -24), 24) }
        player.eq.update(enabled: new.enabled, gains: new.gains)
        store.update(new)
        if let reply { xpc_dictionary_set_bool(reply, "ok", true) }
    case ("status", _):
        if let reply {
            xpc_dictionary_set_bool(reply, "ok", true)
            xpc_dictionary_set_int64(reply, "writeHead", hb_ring_write_head(ringPtr))
        }
    case (let op, _):
        logRefusal("refused \(op) from pid \(xpc_connection_get_pid(peer))")
    }
    if let reply { xpc_connection_send_message(peer, reply) }
}

let listener = xpc_connection_create_mach_service(HB_SERVICE_NAME_STRING, .main, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
xpc_connection_set_event_handler(listener) { peer in
    guard xpc_get_type(peer) == XPC_TYPE_CONNECTION else { return }
    let conn = peer as xpc_connection_t
    let euid = xpc_connection_get_euid(conn)
    let role: Peer
    if let coreaudiodUID, euid == coreaudiodUID {
        // Also require Apple's signature, so only Apple's own Core Audio process qualifies.
        guard xpc_connection_set_peer_code_signing_requirement(conn, "anchor apple") == 0 else {
            xpc_connection_cancel(conn)
            return
        }
        role = .driver
    } else if euid == getuid() {
        role = .app
    } else {
        logRefusal("refused connection from pid \(xpc_connection_get_pid(conn)) (uid \(euid))")
        xpc_connection_cancel(conn)
        return
    }
    xpc_connection_set_event_handler(conn) { message in
        if xpc_get_type(message) == XPC_TYPE_DICTIONARY { handle(message, from: conn, role: role) }
    }
    xpc_connection_activate(conn)
}
xpc_connection_activate(listener)
log.info("HeadsetBar audio helper ready")
dispatchMain()
