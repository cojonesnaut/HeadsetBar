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
        VStack(alignment: .leading, spacing: 14) {
            header
            tabBar

            if model.iCUERunning {
                Card {
                    Label("iCUE is running and may override these settings. Quit it to avoid conflicts.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            switch tab {
            case .lighting:
                titled("Lighting") { lightingCard }
            case .mic:
                titled("Microphone") { microphoneCard }
                titled("Sidetone") { sidetoneCard }
            case .eq:
                titled("Equalizer") { eqCard }
            }

            footer
        }
        .padding(16)
        .frame(width: 330)
        .focusEffectDisabled()  // no square focus rings around the rounded custom buttons
    }

    // MARK: Header & navigation

    private var header: some View {
        let connected = model.lightingConnected || model.audioConnected
        return VStack(spacing: 6) {
            Image(systemName: "headphones")
                .font(.system(size: 34, weight: .medium))
                .padding(.top, 4)
            Text("HS80 RGB USB").font(.headline)
            HStack(spacing: 5) {
                Circle().fill(connected ? Color.green : Color.secondary).frame(width: 6, height: 6)
                Text(connected ? "Connected" : "Not connected")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
        .frame(maxWidth: .infinity)
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(PanelTab.allCases) { t in
                let selected = tab == t
                Button { tab = t } label: {
                    HStack(spacing: 6) {
                        Image(systemName: t.symbol).font(.system(size: 14, weight: .medium))
                        Text(t.title).font(.callout.weight(.medium))
                    }
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selected ? Color.accentColor.opacity(0.35) : .clear))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(CardBackground(radius: 14))
    }

    // MARK: Cards

    private var lightingCard: some View {
        Card {
            ToggleRow(title: "Enable Lighting", subtitle: "Logo light on the headset",
                      isOn: $model.settings.lighting.enabled)
            Divider()
            HStack {
                Text("Effect")
                Spacer(minLength: 8)
                effectMenu
            }
            lightingOptions
                .disabled(!model.settings.lighting.enabled)
                .opacity(model.settings.lighting.enabled ? 1 : 0.5)
            Divider()
            ToggleRow(title: "Off When Idle", subtitle: "When the display sleeps or the Mac locks",
                      isOn: $model.settings.lightsOffWhenIdle)
        }
        .deviceAvailable(model.lightingConnected)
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
        VStack(alignment: .leading, spacing: 12) {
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
                        .fixedSize()
                        .padding(.leading, 6)
                }
            }

            if model.settings.lighting.mode.usesTwoColors {
                HStack(spacing: 10) {
                    Text("Colors")
                    Spacer(minLength: 8)
                    ColorWell(color: $model.settings.lighting.color)
                    Image(systemName: "arrow.left.and.right").font(.caption).foregroundStyle(.secondary)
                    ColorWell(color: $model.settings.lighting.secondColor)
                }
            }

            if model.settings.lighting.mode.usesPalette {
                PaletteEditor(colors: $model.settings.lighting.palette)
            }

            SliderRow(label: "Brightness", value: $model.settings.lighting.brightness)
            if model.settings.lighting.mode.usesSpeed {
                SliderRow(label: "Speed", value: $model.settings.lighting.speed)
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
        Card {
            ToggleRow(title: "Enable Sidetone", subtitle: "Hear your own voice in the headset",
                      isOn: $model.settings.sidetoneOn)
            Divider()
            SliderRow(label: "Level", value: $model.settings.sidetoneLevel)
                .disabled(!model.settings.sidetoneOn)
                .opacity(model.settings.sidetoneOn ? 1 : 0.5)
        }
        .deviceAvailable(model.audioConnected)
    }

    private var microphoneCard: some View {
        Card {
            ToggleRow(title: "Mute Microphone", subtitle: "Follows the headset's mute button too",
                      isOn: Binding(get: { model.micMuted }, set: { model.setMicMuted($0) }))
            Divider()
            SliderRow(label: "Level", value: $model.settings.micLevel)
            Divider()
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mute Light")
                    Text("Logo color while muted").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                ColorWell(color: $model.settings.muteLightColor)
                    .disabled(!model.settings.muteLight)
                    .opacity(model.settings.muteLight ? 1 : 0.4)
                Toggle("", isOn: $model.settings.muteLight).toggleStyle(.switch).labelsHidden()
            }
            Divider()
            ToggleRow(title: "Mute Shortcut", subtitle: "Right ⌘M, from any app",
                      isOn: $model.settings.muteShortcut)
            if model.settings.muteShortcut && !model.muteShortcutAllowed {
                HStack {
                    Hint("Needs Accessibility access to see keys pressed in other apps.")
                    Spacer(minLength: 8)
                    Button("Allow…") { model.requestMuteShortcutAccess() }.controlSize(.small)
                }
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mute Reminder")
                    Text("While you're muted").font(.caption).foregroundStyle(.secondary)
                }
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
        .deviceAvailable(model.audioConnected)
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
        Card {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "waveform.badge.plus").font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Install the EQ audio driver")
                    Text("Adds an “HS80 EQ” output that applies your EQ to every app. Your admin password is needed once. Nothing is recorded.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button {
                model.installDriver()
            } label: {
                HStack(spacing: 6) {
                    if model.driverBusy { ProgressView().controlSize(.small) }
                    Text(model.driverBusy ? "Installing…" : "Install Driver…")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.driverBusy)
            if let message = model.driverMessage { Hint(message) }
        }
    }

    private var eqControlsCard: some View {
        Card {
            ToggleRow(title: "Enable EQ", subtitle: "Applies to everything playing on the headset",
                      isOn: $model.settings.eq.enabled)
            switch model.eqStatus {
            case .headsetMissing:
                statusLabel("Connect the headset to use EQ.", warning: true)
            case .notRouted:
                HStack {
                    statusLabel("Sound isn't going through the EQ output.", warning: true)
                    Spacer(minLength: 4)
                    Button("Fix") { model.useEQOutput() }.controlSize(.small)
                }
            case .active:
                statusLabel("Playing through HS80 EQ", warning: false)
            default:
                EmptyView()
            }
            if model.driverUpdateAvailable || model.driverUpdating {
                HStack {
                    statusLabel(model.driverUpdating ? "Updating the audio driver…" : "An updated audio driver is ready.",
                                warning: !model.driverUpdating)
                    Spacer(minLength: 4)
                    if model.driverUpdating {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Update Driver…") { model.updateDriverIfNeeded(automatic: false) }
                            .controlSize(.small)
                            .disabled(model.driverBusy)
                    }
                }
            }
            if let message = model.driverMessage { Hint(message) }
            Divider()
            HStack {
                Text("Preset")
                Spacer(minLength: 8)
                presetMenu
            }
            EQBands(gains: model.settings.eq.gains) { band, gain in
                model.setEQGain(band: band, to: gain)
            }
            .opacity(model.settings.eq.enabled ? 1 : 0.55)
            Hint("Drag a band to fine-tune. Double-click resets it.")
        }
        .deviceAvailable(model.audioConnected)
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

    private func statusLabel(_ text: String, warning: Bool) -> some View {
        Label(text, systemImage: warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .font(.caption)
            .foregroundStyle(warning ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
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

    private func titled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title)
            content()
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            FooterButton(title: "Open at Login",
                         symbol: model.launchAtLogin ? "checkmark.circle.fill" : "circle",
                         highlighted: model.launchAtLogin) {
                model.setLaunchAtLogin(!model.launchAtLogin)
            }
            FooterButton(title: "Quit", symbol: "power") { NSApp.terminate(nil) }
        }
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

private struct CardBackground: View {
    var radius: CGFloat = 14
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.primary.opacity(0.05))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09)))
    }
}

private struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CardBackground())
    }
}

private struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .tracking(0.8)
            .foregroundStyle(.secondary)
            .padding(.leading, 2)
    }
}

private struct Chip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(0.07)))
                .foregroundStyle(selected ? Color.white : Color.primary)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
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
                Text("Colors")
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
                .font(.system(size: 10, weight: .bold))
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.primary.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

/// Capsule label for the dropdown menus (EQ preset, lighting effect).
private struct MenuPill: View {
    let symbol: String
    let title: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.primary.opacity(0.08)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
        .contentShape(Capsule())
    }
}

private struct SliderRow: View {
    let label: String
    @Binding var value: Double
    var body: some View {
        HStack(spacing: 10) {
            Text(label).frame(width: 74, alignment: .leading)
            Slider(value: $value, in: 0...1).controlSize(.small)
            Text("\(Int((value * 100).rounded()))%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 38, alignment: .trailing)
        }
        .font(.callout)
    }
}

private struct ToggleRow: View {
    let title: String
    var subtitle: String?
    @Binding var isOn: Bool
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn).toggleStyle(.switch).labelsHidden()
        }
    }
}

private struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.tertiary)
    }
}

private struct FooterButton: View {
    let title: String
    let symbol: String
    var highlighted = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(highlighted ? Color.accentColor : Color.primary)
                Text(title)
            }
            .font(.callout.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 32)
            .background(CardBackground(radius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private extension View {
    /// Dims and disables a card while the headset (or that part of it) isn't connected.
    func deviceAvailable(_ available: Bool) -> some View {
        disabled(!available).opacity(available ? 1 : 0.45)
    }
}
