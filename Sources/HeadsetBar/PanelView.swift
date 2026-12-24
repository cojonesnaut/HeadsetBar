import AppKit
import HS80Kit
import SwiftUI

enum PanelTab: String, CaseIterable, Identifiable {
    case lighting, mic, eq
    var id: String { rawValue }
    var title: String {
        switch self {
        case .lighting: "Lighting"
        case .mic: "Mic"
        case .eq: "EQ"
        }
    }
    var symbol: String {
        switch self {
        case .lighting: "lightbulb.max"
        case .mic: "mic"
        case .eq: "slider.vertical.3"
        }
    }
}

struct PanelView: View {
    @ObservedObject var model: AppModel
    @AppStorage("panelTab") private var tab: PanelTab = .lighting

    private let swatches: [RGB] = [
        RGB(1, 0, 0), RGB(1, 0.45, 0), RGB(1, 0.85, 0), RGB(0, 1, 0),
        RGB(0, 0.9, 1), RGB(0, 0.3, 1), RGB(0.6, 0, 1), .white,
    ]

    var body: some View {
        VStack(spacing: PopoverStyle.spacing) {
            header
            PopoverTabBar(selection: $tab)

            if model.iCUERunning {
                PopoverCard {
                    PopoverNotice(text: "iCUE is running and may override these settings. Quit it to avoid conflicts.")
                }
            }

            switch tab {
            case .lighting:
                lightingCard
            case .mic:
                microphoneCard
                sidetoneCard
            case .eq:
                eqCard
            }

            footer
        }
        .padding(PopoverStyle.padding)
        .frame(width: PopoverStyle.width)
        .fixedSize(horizontal: false, vertical: true)
        .focusEffectDisabled()  // no square focus rings around the rounded custom buttons
        // Pinned to the top: the popover animates its size when the tab changes, and a
        // centered layout would make the header and tabs jump meanwhile.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(PopoverColor.text)
        .background(PopoverBackdrop())
    }

    // MARK: Header

    /// The menu bar icon, the headset's name and a connection pill.
    private var header: some View {
        let connected = model.lightingConnected || model.audioConnected
        return VStack(spacing: 6) {
            HeadsetGlyph(muted: model.micMuted)
                .padding(.top, 2)
                .accessibilityHidden(true)
            Text("HS80 RGB USB").font(.headline)
            PopoverStatusPill(text: connected ? "Connected" : "Not connected", isActive: connected)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Cards

    private var lightingCard: some View {
        PopoverCard(title: "Lighting", symbol: "lightbulb.max", isAvailable: model.lightingConnected) {
            ToggleRow(title: "Enable Lighting", subtitle: "Logo light on the headset",
                      isOn: $model.settings.lighting.enabled)
            PopoverDivider()
            HStack {
                Text("Effect").font(PopoverFont.toggle)
                Spacer(minLength: 8)
                effectMenu
            }
            lightingOptions
                .disabled(!model.settings.lighting.enabled)
                .opacity(model.settings.lighting.enabled ? 1 : 0.5)
            PopoverDivider()
            ToggleRow(title: "Off When Idle", subtitle: "When the display sleeps or the Mac locks",
                      isOn: $model.settings.lightsOffWhenIdle)
        }
    }

    private var effectMenu: some View {
        Menu {
            ForEach(LightingMode.effects) { mode in
                Button { model.settings.lighting.mode = mode } label: {
                    if model.settings.lighting.mode == mode {
                        Label(mode.title, systemImage: "checkmark")
                    } else {
                        Text(mode.title)
                    }
                }
            }
        } label: {
            MenuPill(symbol: "sparkles", title: model.settings.lighting.mode.title)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!model.settings.lighting.enabled)
        .opacity(model.settings.lighting.enabled ? 1 : 0.5)
    }

    @ViewBuilder private var lightingOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.settings.lighting.mode.usesColor {
                // Swatches share the row's width equally, so the row can never be wider
                // than the card (a fixed-width row here used to push the panel content sideways).
                HStack(spacing: 0) {
                    ForEach(swatches, id: \.self) { c in
                        let selected = model.settings.lighting.color == c
                        Button { model.settings.lighting.color = c } label: {
                            Circle()
                                .fill(Color(red: c.r, green: c.g, blue: c.b))
                                .frame(width: 20, height: 20)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.95 : 0.15), lineWidth: selected ? 2 : 1))
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    ColorPicker("", selection: colorBinding, supportsOpacity: false)
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                        .padding(.leading, 6)
                }
            }

            if model.settings.lighting.mode.usesTwoColors {
                HStack(spacing: 10) {
                    Text("Colors").font(PopoverFont.row.weight(.medium))
                    Spacer(minLength: 8)
                    ColorWell(color: $model.settings.lighting.color)
                    Image(systemName: "arrow.left.and.right")
                        .font(PopoverFont.row)
                        .foregroundStyle(PopoverColor.secondary)
                    ColorWell(color: $model.settings.lighting.secondColor)
                }
            }

            if model.settings.lighting.mode.usesPalette {
                PaletteEditor(colors: $model.settings.lighting.palette)
            }

            SliderRow(label: "Brightness", symbol: "sun.max.fill", value: $model.settings.lighting.brightness)
            if model.settings.lighting.mode.usesSpeed {
                SliderRow(label: "Speed", symbol: "hare.fill", value: $model.settings.lighting.speed)
            }
            if model.settings.lighting.mode == .audio {
                Hint(audioReactiveHint)
            } else if model.settings.lighting.mode.isAnimated {
                Hint("Effects run while HeadsetBar is open.")
            }
        }
    }

    private var audioReactiveHint: String {
        if model.eqStatus == .needsDriver {
            return "Needs the EQ audio driver. Install it from the EQ tab."
        }
        return model.audioPassesThroughHeadsetBar
            ? "Glows with whatever is playing on the headset."
            : "Reacts to sound playing through HS80 EQ."
    }

    private var sidetoneCard: some View {
        PopoverCard(title: "Sidetone", symbol: "ear", isAvailable: model.audioConnected) {
            ToggleRow(title: "Enable Sidetone", subtitle: "Hear your own voice in the headset",
                      isOn: $model.settings.sidetoneOn)
            PopoverDivider()
            SliderRow(label: "Level", symbol: "ear.fill", value: $model.settings.sidetoneLevel)
                .disabled(!model.settings.sidetoneOn)
                .opacity(model.settings.sidetoneOn ? 1 : 0.5)
        }
    }

    private var microphoneCard: some View {
        PopoverCard(title: "Microphone", symbol: "mic", isAvailable: model.audioConnected) {
            ToggleRow(title: "Mute Microphone", subtitle: "Follows the headset's mute button too",
                      isOn: Binding(get: { model.micMuted }, set: { model.setMicMuted($0) }))
            PopoverDivider()
            SliderRow(label: "Level", symbol: model.micMuted ? "mic.slash.fill" : "mic.fill",
                      value: $model.settings.micLevel, isMuted: model.micMuted) {
                model.setMicMuted(!model.micMuted)
            }
            .help(model.micMuted ? "Click the microphone to unmute" : "Click the microphone to mute")
            PopoverDivider()
            HStack(alignment: .center, spacing: 10) {
                RowTitle(title: "Mute Light", subtitle: "Logo color while muted")
                Spacer(minLength: 8)
                ColorWell(color: $model.settings.muteLightColor)
                    .disabled(!model.settings.muteLight)
                    .opacity(model.settings.muteLight ? 1 : 0.4)
                Toggle("Mute Light", isOn: $model.settings.muteLight)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            PopoverDivider()
            ToggleRow(title: "Mute Shortcut", subtitle: "Right ⌘M, from any app",
                      isOn: $model.settings.muteShortcut)
            if model.settings.muteShortcut && !model.muteShortcutAllowed {
                HStack {
                    Hint("Needs Accessibility access to see keys pressed in other apps.")
                    Spacer(minLength: 8)
                    SmallButton("Allow…") { model.requestMuteShortcutAccess() }
                }
            }
            PopoverDivider()
            HStack {
                RowTitle(title: "Mute Reminder", subtitle: "While you're muted")
                Spacer(minLength: 8)
                Menu {
                    ForEach(Settings.reminderIntervals, id: \.self) { seconds in
                        checkItem(Settings.reminderTitle(seconds), selected: model.settings.muteReminderInterval == seconds) {
                            model.settings.muteReminderInterval = seconds
                        }
                    }
                    if model.settings.muteReminderInterval > 0 {
                        Divider()
                        ForEach(Settings.ReminderStyle.allCases) { style in
                            checkItem(style.title, selected: model.settings.muteReminderStyle == style) {
                                model.settings.muteReminderStyle = style
                            }
                        }
                    }
                } label: {
                    MenuPill(symbol: "bell", title: reminderTitle)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }

    private var reminderTitle: String {
        let s = model.settings
        guard s.muteReminderInterval > 0 else { return "Off" }
        let every = s.muteReminderInterval < 60 ? "\(s.muteReminderInterval) s" : "\(s.muteReminderInterval / 60) min"
        return "\(every) · \(s.muteReminderStyle.title)"
    }

    @ViewBuilder
    private func checkItem(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    @ViewBuilder private var eqCard: some View {
        if model.eqStatus == .needsDriver {
            driverCard
        } else {
            eqControlsCard
        }
    }

    private var driverCard: some View {
        PopoverCard(title: "Equalizer", symbol: "slider.vertical.3") {
            RowTitle(title: "Install the EQ audio driver",
                     subtitle: "Adds an “HS80 EQ” output that applies your EQ to every app. Your admin password is needed once. Nothing is recorded.")
            PopoverFooterButton(title: model.driverBusy ? "Installing…" : "Install Driver…",
                                symbol: "waveform.badge.plus") { model.installDriver() }
                .disabled(model.driverBusy)
            if let message = model.driverMessage { Hint(message) }
        }
    }

    private var eqControlsCard: some View {
        PopoverCard(title: "Equalizer", symbol: "slider.vertical.3", isAvailable: model.audioConnected) {
            ToggleRow(title: "Enable EQ", subtitle: "Applies to everything playing on the headset",
                      isOn: $model.settings.eq.enabled)
            switch model.eqStatus {
            case .headsetMissing:
                PopoverNotice(text: "Connect the headset to use EQ.")
            case .notRouted:
                HStack {
                    PopoverNotice(text: "Sound isn't going through the EQ output.")
                    Spacer(minLength: 4)
                    SmallButton("Fix") { model.useEQOutput() }
                }
            case .active:
                PopoverNotice(text: "Playing through HS80 EQ", isWarning: false)
            default:
                EmptyView()
            }
            if model.driverUpdateAvailable || model.driverUpdating {
                HStack {
                    PopoverNotice(text: model.driverUpdating ? "Updating the audio driver…" : "An updated audio driver is ready.",
                                  isWarning: !model.driverUpdating)
                    Spacer(minLength: 4)
                    if model.driverUpdating {
                        ProgressView().controlSize(.small)
                    } else {
                        SmallButton("Update Driver…") { model.updateDriverIfNeeded(automatic: false) }
                            .disabled(model.driverBusy)
                    }
                }
            }
            if let message = model.driverMessage { Hint(message) }
            PopoverDivider()
            HStack {
                Text("Preset").font(PopoverFont.toggle)
                Spacer(minLength: 8)
                presetMenu
            }
            EQBands(gains: model.settings.eq.gains) { band, gain in
                model.setEQGain(band: band, to: gain)
            }
            .opacity(model.settings.eq.enabled ? 1 : 0.55)
            Hint("Drag a band to fine-tune. Double-click resets it.")
        }
    }

    private var presetMenu: some View {
        let eq = model.settings.eq
        return Menu {
            ForEach(EQPreset.allCases) { p in
                presetItem(.builtIn(p), title: p.title)
            }
            if !eq.customPresets.isEmpty {
                Section("Saved Presets") {
                    ForEach(eq.customPresets) { p in
                        presetItem(.custom(p.id), title: p.name)
                    }
                }
            }
            Divider()
            if let id = model.selectedCustomPresetID, eq.isEdited, let name = eq.customPreset(id)?.name {
                Button("Update “\(name)”") { model.updateEQPreset(id) }
            }
            Button("Save as New Preset…") { model.openPresetManager(editing: nil) }
            Button("Reset EQ") { model.resetEQ() }
            Divider()
            Button("Manage Presets…") { model.openPresetManager(editing: model.selectedCustomPresetID) }
            Divider()
            Button("Uninstall Audio Driver…") { model.uninstallDriver() }
        } label: {
            MenuPill(symbol: "slider.horizontal.3", title: model.eqTitle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    @ViewBuilder
    private func presetItem(_ ref: EQPresetRef, title: String) -> some View {
        Button { model.applyEQPreset(ref) } label: {
            if model.settings.eq.selected == ref {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            PopoverFooterButton(title: "Open at Login",
                                symbol: model.launchAtLogin ? "checkmark.circle.fill" : "circle",
                                isOn: model.launchAtLogin) {
                model.setLaunchAtLogin(!model.launchAtLogin)
            }
            PopoverFooterButton(title: "Quit", symbol: "power") { NSApp.terminate(nil) }
        }
        .padding(.top, 2)
    }

    private var colorBinding: Binding<Color> {
        Binding(
            get: {
                let c = model.settings.lighting.color
                return Color(red: c.r, green: c.g, blue: c.b)
            },
            set: { color in
                guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return }
                model.settings.lighting.color = RGB(Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
            }
        )
    }
}

// MARK: - Building blocks

/// The menu bar icon, large: a ring with the headset inside, or a red crossed-out mic while
/// muted. Same proportions as `StatusPanelController.menuBarIcon`.
private struct HeadsetGlyph: View {
    let muted: Bool
    private let size: CGFloat = 40

    var body: some View {
        let scale = size / 18
        ZStack {
            Circle().inset(by: 1.2 * scale).stroke(lineWidth: 1.4 * scale)
            Image(systemName: muted ? "mic.slash.fill" : "headphones")
                .font(.system(size: (muted ? 9.5 : 10.5) * scale, weight: .bold))
        }
        .foregroundStyle(muted ? Color.red : PopoverColor.text)
        .frame(width: size, height: size)
    }
}

/// A system color well bound to an RGB value.
private struct ColorWell: View {
    @Binding var color: RGB
    var body: some View {
        ColorPicker("", selection: Binding(
            get: { Color(red: color.r, green: color.g, blue: color.b) },
            set: { c in
                guard let ns = NSColor(c).usingColorSpace(.sRGB) else { return }
                color = RGB(Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
            }
        ), supportsOpacity: false)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
    }
}

/// Row of 2–5 color wells with add/remove buttons, used by Color Pulse and Gradient.
private struct PaletteEditor: View {
    @Binding var colors: [RGB]
    private let suggestions: [RGB] = [RGB(1, 0, 0), RGB(1, 0.85, 0), RGB(0, 1, 0), RGB(0, 0.9, 1), RGB(0, 0.3, 1), RGB(0.6, 0, 1)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Colors").font(PopoverFont.row.weight(.medium))
                Spacer(minLength: 4)
                if colors.count > 2 {
                    iconButton("minus") { colors.removeLast() }
                }
                if colors.count < LightingSettings.maxPaletteColors {
                    iconButton("plus") {
                        colors.append(suggestions.first { !colors.contains($0) } ?? .white)
                    }
                }
            }
            // Wells share the row equally, so up to five always fit the card.
            HStack(spacing: 0) {
                ForEach(colors.indices, id: \.self) { i in
                    ColorWell(color: Binding(get: { colors[i] }, set: { colors[i] = $0 }))
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func iconButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(PopoverFont.accessory)
                .foregroundStyle(PopoverColor.secondary)
                .frame(width: 20, height: 20)
                .background(PopoverColor.wash, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

/// Label for the dropdown menus (EQ preset, lighting effect, mute reminder).
private struct MenuPill: View {
    let symbol: String
    let title: String
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down").font(PopoverFont.accessory)
        }
        .font(PopoverFont.value)
        .foregroundStyle(PopoverColor.secondary)
        .padding(.horizontal, 8)
        .frame(minHeight: 22)
        .background(PopoverColor.wash, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// A slider under its name and percentage.
private struct SliderRow: View {
    let label: String
    let symbol: String
    @Binding var value: Double
    var isMuted = false
    var onIconTap: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(label).font(PopoverFont.row.weight(.medium))
                Spacer(minLength: 6)
                Text("\(Int((value * 100).rounded()))%")
                    .font(PopoverFont.note)
                    .foregroundStyle(PopoverColor.secondary)
                    .monospacedDigit()
            }
            .accessibilityHidden(true)
            FaderSlider(value: $value, symbol: symbol, isMuted: isMuted, onIconTap: onIconTap)
                .accessibilityLabel(label)
        }
    }
}

/// The name of a setting and what it does.
private struct RowTitle: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(PopoverFont.toggle)
            Text(subtitle)
                .font(PopoverFont.toggleNote)
                .foregroundStyle(PopoverColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    var body: some View {
        HStack(spacing: 10) {
            RowTitle(title: title, subtitle: subtitle).accessibilityHidden(true)
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityHint(subtitle)
        }
    }
}

private struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(PopoverFont.note)
            .foregroundStyle(PopoverColor.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Glass button at the end of a row, e.g. "Allow…".
private struct SmallButton: View {
    let title: String
    let action: () -> Void
    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }
    var body: some View {
        Button(title, action: action)
            .font(PopoverFont.value)
            .foregroundStyle(PopoverColor.secondary)
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .fixedSize()
    }
}
