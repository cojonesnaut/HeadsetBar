import AppKit
import Combine
import CoreAudio
import HS80Kit
import ServiceManagement

struct Settings: Codable, Equatable {
    var lighting = LightingSettings()
    var sidetoneOn = true
    var sidetoneLevel: Double = 0.2
    var micLevel: Double = 0.7
    var eq = EQSettings()
    /// Logo shows `muteLightColor` while the mic is muted (works even with lighting off).
    var muteLight = true
    var muteLightColor = RGB(1, 0, 0)
    /// While muted, remind every N seconds (0 = off).
    var muteReminderInterval = 30
    var muteReminderStyle = ReminderStyle.flash
    /// Sidetone pauses while the mic is muted.
    /// No longer used: sidetone always rests while muted (the headset silences it then anyway).
    var sidetoneFollowsMute = true
    /// Logo goes dark while the display sleeps, the Mac sleeps or the screen is locked.
    var lightsOffWhenIdle = true
    /// Right ⌘M toggles the mic mute from any app (needs Accessibility access).
    var muteShortcut = true

    enum ReminderStyle: String, Codable, CaseIterable, Identifiable {
        case flash, beep, both
        var id: String { rawValue }
        var title: String {
            switch self {
            case .flash: "Flash"
            case .beep: "Beep"
            case .both: "Flash + Beep"
            }
        }
        var flashes: Bool { self != .beep }
        var beeps: Bool { self != .flash }
    }

    static let reminderIntervals = [0, 5, 10, 15, 30, 60, 120, 300]

    static func reminderTitle(_ seconds: Int) -> String {
        seconds == 0 ? "Off" : seconds < 60 ? "Every \(seconds) s" : "Every \(seconds / 60) min"
    }

    init() {}

    // Missing keys fall back to defaults, so settings saved by older versions still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        lighting = try c.decodeIfPresent(LightingSettings.self, forKey: .lighting) ?? d.lighting
        sidetoneOn = try c.decodeIfPresent(Bool.self, forKey: .sidetoneOn) ?? d.sidetoneOn
        sidetoneLevel = try c.decodeIfPresent(Double.self, forKey: .sidetoneLevel) ?? d.sidetoneLevel
        micLevel = try c.decodeIfPresent(Double.self, forKey: .micLevel) ?? d.micLevel
        eq = try c.decodeIfPresent(EQSettings.self, forKey: .eq) ?? d.eq
        muteLight = try c.decodeIfPresent(Bool.self, forKey: .muteLight) ?? d.muteLight
        muteLightColor = try c.decodeIfPresent(RGB.self, forKey: .muteLightColor) ?? d.muteLightColor
        muteReminderInterval = try c.decodeIfPresent(Int.self, forKey: .muteReminderInterval) ?? d.muteReminderInterval
        muteReminderStyle = (try? c.decodeIfPresent(ReminderStyle.self, forKey: .muteReminderStyle)) ?? d.muteReminderStyle
        sidetoneFollowsMute = try c.decodeIfPresent(Bool.self, forKey: .sidetoneFollowsMute) ?? d.sidetoneFollowsMute
        lightsOffWhenIdle = try c.decodeIfPresent(Bool.self, forKey: .lightsOffWhenIdle) ?? d.lightsOffWhenIdle
        muteShortcut = try c.decodeIfPresent(Bool.self, forKey: .muteShortcut) ?? d.muteShortcut
    }
}

/// Owns the headset connections and keeps the headset in sync with the saved settings.
/// Everything runs on the main thread.
final class AppModel: ObservableObject {
    @Published var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            save()
            if settings.lighting != oldValue.lighting {
                applyLighting()
                routeEQ()  // Audio Reactive needs sound to pass through the EQ device
            } else if settings.muteLight != oldValue.muteLight || settings.muteLightColor != oldValue.muteLightColor
                        || settings.lightsOffWhenIdle != oldValue.lightsOffWhenIdle {
                applyLighting()
            }
            if settings.micLevel != oldValue.micLevel, audio.isConnected {
                audio.setMicLevel(settings.micLevel)
            }
            if settings.sidetoneOn != oldValue.sidetoneOn {
                applySidetone(resetSwitch: true)  // switching it on is also the way to fix it by hand
            } else if settings.sidetoneLevel != oldValue.sidetoneLevel, audio.isConnected,
                      settings.sidetoneOn, !micMuted {
                audio.setSidetoneLevel(settings.sidetoneLevel)  // slider drag: just the new level
            }
            if settings.muteReminderInterval != oldValue.muteReminderInterval
                || settings.muteReminderStyle != oldValue.muteReminderStyle {
                updateMuteReminder()
            }
            if settings.eq != oldValue.eq { applyEQ() }
            if settings.muteShortcut != oldValue.muteShortcut { muteShortcut.setEnabled(settings.muteShortcut) }
        }
    }
    enum EQStatus: Equatable {
        case needsDriver, off, active, headsetMissing, notRouted
    }
    @Published private(set) var eqStatus: EQStatus = .off
    @Published private(set) var driverBusy = false
    /// The installed driver is older than the one in this app and wasn't updated (prompt cancelled).
    @Published private(set) var driverUpdateAvailable = false
    @Published private(set) var driverUpdating = false
    @Published var driverMessage: String?
    @Published private(set) var lightingConnected = false
    @Published private(set) var audioConnected = false
    @Published private(set) var micMuted = false {
        didSet {
            guard micMuted != oldValue else { return }
            applyLighting()        // mute light
            scheduleSidetone(unmuting: !micMuted)  // sidetone follows mute (never touches the mic level)
            updateMuteReminder()   // start/stop reminders
        }
    }
    /// Display asleep, Mac asleep, or screen locked.
    @Published private(set) var isIdle = false {
        didSet { if isIdle != oldValue { applyLighting() } }
    }
    private var pendingSidetone: DispatchWorkItem?
    /// Headset device the mic level and sidetone were last applied to.
    private var appliedAudioDevice: AudioObjectID?
    private var reminderTimer: Timer?
    private var flashStart: Date?
    private static let flashDuration = 0.9  // three quick blinks
    @Published private(set) var iCUERunning = false
    @Published private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    /// HeadsetBar has Accessibility access, which the mute shortcut needs.
    @Published private(set) var muteShortcutAllowed = false

    private let hid = HeadsetHID()
    private let audio = HeadsetAudio()
    private let eqBridge = EQBridge()
    private let muteShortcut = MuteShortcut()
    /// Inputs the output routing last acted on; routing only changes when these change,
    /// so picking another output yourself in Sound settings isn't overridden (picking the HS80
    /// itself is: see defaultOutputChanged()).
    private var lastRouting: (enabled: Bool, headset: AudioObjectID?, driver: Bool)?
    private var animationTimer: Timer?
    private let startTime = Date()
    private var observers: [NSObjectProtocol] = []
    private static let settingsKey = "settings"
    /// App version whose automatic driver update the user cancelled (so it isn't asked again).
    private static let declinedDriverUpdateKey = "declinedDriverUpdate"
    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
    }

    init() {
        let saved = UserDefaults.standard.data(forKey: Self.settingsKey)
            .flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
        var initial = saved ?? Settings()
        if saved == nil {
            // First run: start from whatever the headset is set to now.
            if let v = audio.micLevel { initial.micLevel = v }
            if let v = audio.sidetoneLevel, v > 0 { initial.sidetoneLevel = v }
        }
        settings = initial

        // The headset's mute button only reports presses; we do the muting (as iCUE did).
        hid.onMuteButton = { [weak self] in self?.toggleMicMute() }
        // Right ⌘M: same as the headset's button. Without a headset the keystroke goes
        // through to the front app (⌘M = minimize) instead.
        muteShortcut.onPress = { [weak self] in
            guard let self, audio.isConnected else { return false }
            // Return to the event tap right away; CoreAudio calls can be slow.
            DispatchQueue.main.async { self.toggleMicMute() }
            return true
        }
        muteShortcut.onTrustChange = { [weak self] allowed in self?.muteShortcutAllowed = allowed }
        muteShortcutAllowed = muteShortcut.isTrusted
        muteShortcut.setEnabled(settings.muteShortcut)
        hid.onConnectionChange = { [weak self] connected in
            guard let self else { return }
            lightingConnected = connected
            if connected { applyLighting() } else { stopAnimation() }
        }
        audio.onChange = { [weak self] in
            guard let self else { return }
            let wasConnected = audioConnected
            audioConnected = audio.isConnected
            micMuted = audio.micMuted ?? false
            // A new device ID without a disconnect means coreaudiod restarted and rewrote the
            // headset's controls from its own saved values: put ours back.
            if audioConnected && (!wasConnected || audio.deviceID != appliedAudioDevice) { applyAudio() }
            routeEQ()  // headset or driver came or went
        }
        eqBridge.observeDefaultOutput { [weak self] in self?.defaultOutputChanged() }

        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // The headset can drop back to its own lighting while the Mac sleeps.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.reapplyAll() }
        })
        // Idle: display sleep, system sleep, screen lock → lights off (if enabled).
        let idleEvents: [(NotificationCenter, Notification.Name, Bool)] = [
            (ws, NSWorkspace.screensDidSleepNotification, true),
            (ws, NSWorkspace.screensDidWakeNotification, false),
            (ws, NSWorkspace.willSleepNotification, true),
            (ws, NSWorkspace.didWakeNotification, false),
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked"), true),
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsUnlocked"), false),
        ]
        for (center, name, idle) in idleEvents {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.isIdle = idle
            })
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.checkICUE()
            })
        }

        lightingConnected = hid.isConnected
        audioConnected = audio.isConnected
        micMuted = audio.micMuted ?? false
        checkICUE()
        reapplyAll()
        // After an app update the old driver and helper are still installed: replace them.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.updateDriverIfNeeded(automatic: true) }
    }

    // MARK: Actions

    func setMicMuted(_ muted: Bool) {
        if muted, audio.isConnected { audio.setSidetoneLevel(0) }  // silence sidetone before the mic flips
        audio.setMicMuted(muted)
        micMuted = audio.micMuted ?? muted
    }

    /// Set by the menu bar controller: shows the on-screen muted/unmuted popup.
    var onMuteToggled: ((Bool) -> Void)?

    /// Headset button or shortcut: flip the mute and say so on screen (the panel's own
    /// switch doesn't need the popup; you're looking at it).
    private func toggleMicMute() {
        setMicMuted(!micMuted)
        onMuteToggled?(micMuted)
    }

    func refreshFromDevice() {
        audio.refresh()
        audioConnected = audio.isConnected
        micMuted = audio.micMuted ?? false
        checkICUE()
    }

    /// Opens the system prompt for Accessibility access (needed by the mute shortcut).
    func requestMuteShortcutAccess() { muteShortcut.requestAccess() }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("HeadsetBar: launch at login change failed: \(error)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// Called when the app quits: give lighting back to the headset.
    func shutdown() {
        stopAnimation()
        hid.release()
        // EQ keeps working without the app: the helper plays and applies the last settings.
    }

    // MARK: EQ actions

    /// Set by the menu bar controller: opens the Manage Presets window
    /// (editing a saved preset, or a new one from the current curve when nil).
    var onOpenPresetManager: ((UUID?) -> Void)?

    /// Name shown on the preset dropdown.
    var eqTitle: String {
        guard let ref = settings.eq.selected, let name = settings.eq.name(of: ref) else { return "Custom" }
        return settings.eq.isEdited ? "\(name) (edited)" : name
    }

    /// The selected saved preset, if any.
    var selectedCustomPresetID: UUID? {
        if case .custom(let id) = settings.eq.selected, settings.eq.customPreset(id) != nil { return id }
        return nil
    }

    func applyEQPreset(_ ref: EQPresetRef) {
        guard let gains = settings.eq.gains(of: ref) else { return }
        var eq = settings.eq
        eq.selected = ref
        eq.gains = gains
        settings.eq = eq
    }

    func resetEQ() { applyEQPreset(.builtIn(.flat)) }

    func setEQGain(band: Int, to gain: Double) {
        settings.eq.gains[band] = (min(max(gain, -EQSettings.maxGain), EQSettings.maxGain) * 2).rounded() / 2  // 0.5 dB steps
    }

    /// Saves the current curve as a new preset and selects it.
    @discardableResult
    func saveNewEQPreset(name: String) -> UUID {
        let preset = CustomEQPreset(name: Self.cleanName(name), gains: settings.eq.gains)
        var eq = settings.eq
        eq.customPresets.append(preset)
        eq.selected = .custom(preset.id)
        settings.eq = eq
        return preset.id
    }

    /// Overwrites a saved preset with the current curve (and optionally a new name).
    func updateEQPreset(_ id: UUID, name: String? = nil) {
        guard let i = settings.eq.customPresets.firstIndex(where: { $0.id == id }) else { return }
        var eq = settings.eq
        if let name { eq.customPresets[i].name = Self.cleanName(name) }
        eq.customPresets[i].gains = eq.gains
        eq.selected = .custom(id)
        settings.eq = eq
    }

    func deleteEQPreset(_ id: UUID) {
        var eq = settings.eq
        eq.customPresets.removeAll { $0.id == id }
        if eq.selected == .custom(id) { eq.selected = nil }
        settings.eq = eq
    }

    func openPresetManager(editing id: UUID?) { onOpenPresetManager?(id) }

    private static func cleanName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled" : trimmed
    }

    // MARK: Applying settings

    private func reapplyAll() {
        hid.resync()
        applyLighting()
        applyAudio()
        applyEQ()
        updateMuteReminder()  // also covers launching while already muted
    }

    private func applyEQ() {
        if eqBridge.driverInstalled { eqBridge.send(settings.eq) }
        routeEQ()
    }

    /// Moves system output onto the EQ device (or back) when EQ on/off, the headset or the
    /// driver changes, then refreshes the status shown in the panel.
    private func routeEQ(force: Bool = false) {
        let headset = HeadsetAudio.findHeadset()
        // Sound goes through the EQ device when EQ is on, or when Audio Reactive lighting needs
        // to hear it (EQ off just means the helper passes the audio through unchanged).
        let inputs = (enabled: needsEQOutput, headset: headset, driver: eqBridge.driverInstalled)
        let changed = lastRouting.map { $0.enabled != inputs.enabled || $0.headset != inputs.headset || $0.driver != inputs.driver } ?? true
        if (changed || force) && inputs.driver {
            if inputs.enabled, let headset {
                eqBridge.send(settings.eq)
                eqBridge.routeThroughEQ(headset: headset)
            } else {
                eqBridge.routeDirect(headset: headset)
            }
        }
        lastRouting = inputs
        eqStatus = !inputs.driver ? .needsDriver
            : !settings.eq.enabled ? .off
            : headset == nil ? .headsetMissing
            : eqBridge.isRoutedThroughEQ ? .active : .notRouted
    }

    /// The system output changed. Picking the HS80 itself while EQ is on would play without the
    /// EQ, so sound goes back through the EQ device (which plays on the HS80 anyway). Any other
    /// output, such as speakers or AirPods, is left as chosen.
    private func defaultOutputChanged() {
        if !driverBusy, needsEQOutput, let headset = HeadsetAudio.findHeadset(),
           eqBridge.defaultOutput == headset, eqBridge.driverInstalled {
            eqBridge.send(settings.eq)
            eqBridge.routeThroughEQ(headset: headset)
        }
        routeEQ()  // refresh the status shown in the panel
    }

    // MARK: Driver

    func useEQOutput() { routeEQ(force: true) }

    func installDriver() {
        driverBusy = true
        driverMessage = nil
        eqBridge.install { [weak self] result in
            self?.driverFinished(result, success: nil)
        }
    }

    /// Reinstalls the bundled driver and helper when the installed ones are from another version.
    /// Automatic (at launch) it asks once per app version; cancelling leaves an "Update Driver…" button.
    func updateDriverIfNeeded(automatic: Bool) {
        guard !driverBusy, eqBridge.driverOutdated else {
            driverUpdateAvailable = false
            return
        }
        if automatic, UserDefaults.standard.string(forKey: Self.declinedDriverUpdateKey) == Self.appVersion {
            driverUpdateAvailable = true
            return
        }
        driverBusy = true
        driverUpdating = true
        driverMessage = nil
        let prompt = "HeadsetBar was updated and needs to update its audio driver."
        eqBridge.install(prompt: prompt) { [weak self] result in
            guard let self else { return }
            driverUpdating = false
            switch result {
            case .success:
                UserDefaults.standard.removeObject(forKey: Self.declinedDriverUpdateKey)
                driverUpdateAvailable = false
                driverFinished(result, success: "Audio driver updated.")
            case .failure:
                UserDefaults.standard.set(Self.appVersion, forKey: Self.declinedDriverUpdateKey)
                driverUpdateAvailable = true
                driverFinished(result, success: nil)
            }
        }
    }

    func uninstallDriver() {
        // Busy first, so moving sound onto the headset isn't undone by defaultOutputChanged().
        driverBusy = true
        // Put sound back on the headset before the EQ device disappears.
        eqBridge.routeDirect(headset: HeadsetAudio.findHeadset())
        driverMessage = nil
        eqBridge.uninstall { [weak self] result in
            self?.driverFinished(result, success: "Audio driver removed.")
        }
    }

    private func driverFinished(_ result: Result<Void, Error>, success: String?) {
        if case .failure(let error) = result { driverMessage = error.localizedDescription }
        else { driverMessage = success }
        // coreaudiod restarts after (un)installing; give it a moment, then re-check everything.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self else { return }
            driverBusy = false
            driverUpdateAvailable = eqBridge.driverOutdated
            refreshFromDevice()
            applyAudio()  // coreaudiod restarted and restored its own saved headset settings
            lastRouting = nil
            applyEQ()
        }
    }

    private func applyAudio() {
        guard audio.isConnected else { return }
        appliedAudioDevice = audio.deviceID
        audio.setMicLevel(settings.micLevel)
        applySidetone()
    }

    /// The headset silences sidetone while the mic is muted anyway; keeping the level at 0 then
    /// means pressing the mute button can never leak into your ears on unmute.
    private var sidetoneShouldBeOn: Bool { settings.sidetoneOn && !micMuted }

    /// Muting silences sidetone right away. Unmuting keeps it silent a moment (the headset flips
    /// its own sidetone switch meanwhile) and then restores the level in one write: several quick
    /// level changes in a row are audible as a buzz on the HS80. Repeated presses collapse into one.
    private func scheduleSidetone(unmuting: Bool) {
        pendingSidetone?.cancel()
        guard unmuting else { return applySidetone() }
        if audio.isConnected { audio.setSidetoneLevel(0) }
        let work = DispatchWorkItem { [weak self] in self?.applySidetone() }
        pendingSidetone = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Sidetone is only on when the switch is on and the mic isn't muted.
    /// It's driven by the level alone (0 = off); see `HeadsetAudio.setSidetone(level:)`.
    private func applySidetone(resetSwitch: Bool = false) {
        guard audio.isConnected else { return }
        audio.setSidetone(level: sidetoneShouldBeOn ? settings.sidetoneLevel : nil, resetSwitch: resetSwitch)
    }

    private var muteLightActive: Bool { settings.muteLight && micMuted }

    /// Lights are forced dark because the Mac is idle.
    private var idleDark: Bool { isIdle && settings.lightsOffWhenIdle }

    /// A mute reminder flash is in progress.
    private var flashing: Bool {
        flashStart.map { Date().timeIntervalSince($0) < Self.flashDuration } ?? false
    }

    private func applyLighting() {
        guard hid.isConnected else { return }
        let animate = !idleDark && (flashing || (settings.lighting.isAnimating && !muteLightActive))
        if animate {
            startAnimation()
        } else {
            stopAnimation()
            renderFrame()
        }
    }

    // MARK: Mute reminder

    /// (Re)starts the repeating reminder while muted; stops it otherwise.
    private func updateMuteReminder() {
        reminderTimer?.invalidate()
        reminderTimer = nil
        let interval = settings.muteReminderInterval
        guard micMuted, interval > 0 else { return }
        let timer = Timer(timeInterval: TimeInterval(interval), repeats: true) { [weak self] _ in self?.remindMuted() }
        RunLoop.main.add(timer, forMode: .common)
        reminderTimer = timer
    }

    private func remindMuted() {
        guard micMuted else { return updateMuteReminder() }
        let style = settings.muteReminderStyle
        if style.beeps, let sound = NSSound(named: "Tink")?.copy() as? NSSound {
            sound.volume = 0.35
            sound.play()
        }
        if style.flashes && !idleDark {
            flashStart = Date()
            applyLighting()
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.flashDuration + 0.05) { [weak self] in
                self?.flashStart = nil
                self?.applyLighting()
            }
        }
    }

    /// True while Audio Reactive lighting is selected and on.
    var audioReactiveActive: Bool { settings.lighting.enabled && settings.lighting.mode == .audio }

    private var needsEQOutput: Bool { settings.eq.enabled || audioReactiveActive }

    /// Whether audio is currently passing through HeadsetBar (needed for Audio Reactive).
    var audioPassesThroughHeadsetBar: Bool { eqBridge.isRoutedThroughEQ }

    private func renderFrame() {
        if idleDark {
            hid.setColor(red: 0, green: 0, blue: 0)
            return
        }
        if let start = flashStart, flashing {
            // Three quick blinks in the mute light color.
            let on = Int(Date().timeIntervalSince(start) / 0.15) % 2 == 0
            let c = settings.muteLightColor.scaled(on ? max(settings.lighting.brightness, 0.5) : 0)
            hid.setColor(red: c.r, green: c.g, blue: c.b)
            return
        }
        if muteLightActive {
            // Solid status color; follows the lighting brightness but never so dim it's missed.
            let c = settings.muteLightColor.scaled(max(settings.lighting.brightness, 0.35))
            hid.setColor(red: c.r, green: c.g, blue: c.b)
            return
        }
        let level = audioReactiveActive ? eqBridge.audioLevel() : 0
        let c = settings.lighting.frame(at: Date().timeIntervalSince(startTime), audioLevel: level)
        hid.setColor(red: c.r, green: c.g, blue: c.b)
    }

    private func startAnimation() {
        guard animationTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.renderFrame() }
        RunLoop.main.add(timer, forMode: .common)  // keep animating while the panel is being dragged
        animationTimer = timer
    }

    private func stopAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
    }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    private func checkICUE() {
        iCUERunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleURL?.lastPathComponent == "iCUE.app"
        }
    }
}
