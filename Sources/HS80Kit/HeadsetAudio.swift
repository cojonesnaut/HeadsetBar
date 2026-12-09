import CoreAudio
import Foundation

/// Sidetone and microphone controls. The headset exposes these as standard USB Audio
/// controls, which macOS surfaces as:
/// - mic level / mute: input-scope volume and mute
/// - sidetone: play-through-scope volume (element 1) and mute (element 0); see `setSidetone(level:)`
public final class HeadsetAudio {
    /// Called on the main queue when the headset appears/disappears or its mic mute changes.
    public var onChange: (() -> Void)?
    public private(set) var deviceID: AudioObjectID?
    public var isConnected: Bool { deviceID != nil }

    private var watchedDevice: AudioObjectID?
    private lazy var deviceListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.onChange?()
    }

    public init() {
        refresh()
        var addr = Self.address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            self?.refresh()
            self?.onChange?()
        }
    }

    public func refresh() {
        deviceID = Self.findHeadset()
        guard deviceID != watchedDevice else { return }
        if let old = watchedDevice {
            var addr = Self.address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput)
            AudioObjectRemovePropertyListenerBlock(old, &addr, .main, deviceListener)
        }
        if let new = deviceID {
            var addr = Self.address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput)
            AudioObjectAddPropertyListenerBlock(new, &addr, .main, deviceListener)
        }
        watchedDevice = deviceID
    }

    // MARK: Controls

    /// CoreAudio's persistent identifier for the headset (used by the EQ tap).
    public var deviceUID: String? {
        guard let id = deviceID else { return nil }
        var addr = Self.address(kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    public var micLevel: Double? { float(kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeInput, 0) }
    public func setMicLevel(_ v: Double) { setFloat(v, kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeInput, 0) }

    public var micMuted: Bool? { uint(kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput, 0).map { $0 != 0 } }
    public func setMicMuted(_ m: Bool) { setUInt(m ? 1 : 0, kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput, 0) }

    /// Sidetone level (play-through volume, element 1): level 0 is silent, any other level is
    /// audible as long as the sidetone switch (below) is on. Muting and unmuting use the level only.
    public var sidetoneLevel: Double? { float(kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopePlayThrough, 1) }
    public func setSidetoneLevel(_ v: Double) { setFloat(v, kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopePlayThrough, 1) }

    /// The HS80's sidetone switch is the play-through "mute" control (element 0), with its meaning
    /// reversed: 1 lets sidetone through, 0 silences it. macOS only reports the value it last wrote,
    /// and macOS writes its saved value back whenever coreaudiod restarts (e.g. after installing
    /// the audio driver), which can leave sidetone silent at any level. Writing 1 turns it back on.
    private var sidetoneSwitch: UInt32? { uint(kAudioDevicePropertyMute, kAudioDevicePropertyScopePlayThrough, 0) }
    private func setSidetoneSwitch(_ on: Bool) { setUInt(on ? 1 : 0, kAudioDevicePropertyMute, kAudioDevicePropertyScopePlayThrough, 0) }

    /// Turns sidetone on at `level`, or off (`nil`). macOS skips writes that match its cached value,
    /// so when the level is already set it's nudged by one small step first. That makes sure the
    /// headset really receives it, without cutting the sound to silence in between.
    /// `resetSwitch` (for an explicit "turn sidetone on") also re-sends the sidetone switch even
    /// when macOS believes it's already on, in case the headset changed it on its own.
    public func setSidetone(level: Double?, resetSwitch: Bool = false) {
        guard let level, level > 0 else { return setSidetoneLevel(0) }
        if resetSwitch, sidetoneSwitch == 1 { setSidetoneSwitch(false) }
        if sidetoneSwitch != 1 { setSidetoneSwitch(true) }
        if let current = sidetoneLevel, abs(current - level) < 0.02 {
            setSidetoneLevel(level > 0.5 ? level - 0.03 : level + 0.03)
        }
        setSidetoneLevel(level)
    }

    // MARK: CoreAudio helpers

    private static func address(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ el: UInt32 = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: el)
    }

    private func float(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ el: UInt32) -> Double? {
        guard let id = deviceID else { return nil }
        var addr = Self.address(sel, scope, el)
        var v: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr ? Double(v) : nil
    }

    private func setFloat(_ value: Double, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ el: UInt32) {
        guard let id = deviceID else { return }
        var addr = Self.address(sel, scope, el)
        var v = Float32(min(max(value, 0), 1))
        AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }

    private func uint(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ el: UInt32) -> UInt32? {
        guard let id = deviceID else { return nil }
        var addr = Self.address(sel, scope, el)
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr ? v : nil
    }

    private func setUInt(_ value: UInt32, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ el: UInt32) {
        guard let id = deviceID else { return }
        var addr = Self.address(sel, scope, el)
        var v = value
        AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v)
    }

    /// The real USB headset (not iCUE's virtual "[iCUE] …" device).
    public static func findHeadset() -> AudioObjectID? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return nil }
        return ids.first { id in
            name(of: id).contains("HS80") && transport(of: id) == kAudioDeviceTransportTypeUSB
        }
    }

    private static func name(of id: AudioObjectID) -> String {
        var addr = address(kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr, let name else { return "" }
        return name.takeRetainedValue() as String
    }

    private static func transport(of id: AudioObjectID) -> UInt32 {
        var addr = address(kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal)
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v)
        return v
    }
}
