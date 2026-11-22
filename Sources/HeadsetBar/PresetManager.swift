import AppKit
import HS80Kit
import SwiftUI

/// Which preset the Manage Presets window is editing. The band sliders always edit the
/// live EQ curve, so changes are heard immediately; Save/Update stores that curve.
final class PresetEditorState: ObservableObject {
    @Published var editingID: UUID?  // nil = new preset
    @Published var name = ""

    func startNew() {
        editingID = nil
        name = "New Preset"
    }

    func edit(_ id: UUID, model: AppModel) {
        guard let preset = model.settings.eq.customPreset(id) else { return startNew() }
        editingID = id
        name = preset.name
        model.applyEQPreset(.custom(id))
    }
}

/// Owns the Manage Presets window.
final class PresetManagerWindowController {
    private let model: AppModel
    private let state = PresetEditorState()
    private var window: NSWindow?

    init(model: AppModel) { self.model = model }

    func show(editing id: UUID?) {
        if let id { state.edit(id, model: model) } else { state.startNew() }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 400),
                             styleMask: [.titled, .closable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = "Manage Presets"
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: PresetManagerView(model: model, state: state))
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct PresetManagerView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var state: PresetEditorState

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            editor
        }
        .frame(width: 620, height: 400)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("SAVED PRESETS")
                .font(.caption.weight(.semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 6)

            List(selection: Binding(
                get: { state.editingID },
                set: { id in if let id { state.edit(id, model: model) } }
            )) {
                ForEach(model.settings.eq.customPresets) { preset in
                    Text(preset.name).tag(Optional(preset.id))
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            Divider()
            Button { state.startNew() } label: {
                Label("New Preset", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(12)
        }
        .frame(width: 190)
        .background(Color.primary.opacity(0.03))
    }

    // MARK: Editor

    private var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(state.editingID == nil ? "New Preset" : "Edit Preset").font(.title3.weight(.semibold))
                Text("Adjust the bands to hear changes instantly, then save the preset.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            TextField("Preset name", text: $state.name)
                .textFieldStyle(.roundedBorder)

            EQBands(gains: model.settings.eq.gains, height: 150) { band, gain in
                model.setEQGain(band: band, to: gain)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))

            if !model.settings.eq.enabled {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.slash").foregroundStyle(.secondary)
                    Text("EQ is off, so you won't hear these changes.").foregroundStyle(.secondary)
                    Button("Turn On EQ") { model.settings.eq.enabled = true }
                        .buttonStyle(.link)
                }
                .font(.callout)
            }

            Spacer(minLength: 0)

            HStack {
                if let id = state.editingID {
                    Button("Delete Preset", role: .destructive) {
                        model.deleteEQPreset(id)
                        state.startNew()
                    }
                }
                Button("Reset Bands") { model.resetEQ() }
                Spacer()
                Button(state.editingID == nil ? "Save Preset" : "Update Preset") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(state.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
    }

    private func save() {
        if let id = state.editingID {
            model.updateEQPreset(id, name: state.name)
        } else {
            state.editingID = model.saveNewEQPreset(name: state.name)
        }
    }
}
