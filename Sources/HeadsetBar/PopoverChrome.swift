import AppKit
import SwiftUI

// The popover's look: Liquid Glass cards and a tab bar inside a system NSPopover,
// which supplies the outer glass, arrow and shadow.
// Adapted from MIT-licensed code, see THIRD_PARTY_NOTICES.md.

enum PopoverStyle {
    static let width: CGFloat = 330
    static let padding: CGFloat = 14
    static let spacing: CGFloat = 12
    static let cardRadius: CGFloat = 20
}

enum PopoverFont {
    /// Card headings ("Lighting", "Microphone").
    static let title = Font.system(size: 13, weight: .semibold)
    /// Names of sliders and other rows in a card.
    static let row = Font.system(size: 11)
    /// Values and dropdowns at the end of a row.
    static let value = Font.system(size: 11, weight: .medium)
    /// Explanations under a row.
    static let note = Font.system(size: 10.5)
    /// The name of a switch, and what it does.
    static let toggle = Font.system(size: 12, weight: .semibold)
    static let toggleNote = Font.system(size: 10)
    /// The buttons under the cards.
    static let footer = Font.system(size: 10.5, weight: .semibold)
    static let footerIcon = Font.system(size: 11, weight: .medium)
    /// Disclosure chevrons.
    static let accessory = Font.system(size: 9, weight: .semibold)
    /// Icons and names in the tab bar.
    static let tabIcon = Font.system(size: 16, weight: .medium)
    static let tabTitle = Font.system(size: 10, weight: .medium)
}

/// Not SwiftUI's own `.secondary`, which glass makes much fainter.
enum PopoverColor {
    /// Not quite solid: glass turns solid text pure white, which glares.
    static let text = Color.primary.opacity(0.99)
    static let secondary = Color.primary.opacity(0.79)
    static let tertiary = Color.primary.opacity(0.395)
    static let divider = Color.primary.opacity(0.12)
    /// The quiet fill behind pills and dropdowns.
    static let wash = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(white: isDark ? 1 : 0, alpha: 0.07)
    })
}

// MARK: - Glass

/// The soft tint over the popover's own glass. Keeps the desktop behind it soft and text readable.
struct PopoverBackdrop: View {
    /// The Liquid Glass slider in System Settings > Appearance, 0 (clear) to 1 (tinted). System
    /// glass follows it by itself; this tint has to look. There is no API for it, so without
    /// the value it's as if fully tinted.
    @AppStorage("NSGlassTintAmount") private var glassTint = 1.0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            if reduceTransparency {
                Color(nsColor: .windowBackgroundColor)
            } else {
                let amount = 0.45 + 0.55 * min(max(glassTint, 0), 1)
                colorScheme == .dark ? Color.black.opacity(0.4 * amount) : Color.white.opacity(0.45 * amount)
            }
        }
        .ignoresSafeArea()  // under the arrow too
    }
}

private struct PopoverGlass<S: Shape>: ViewModifier {
    let shape: S

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background {
                shape.fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(shape.stroke(Color.primary.opacity(contrast == .increased ? 0.55 : 0.18), lineWidth: 1))
            }
        } else {
            content
                .glassEffect(.regular, in: shape)
                .overlay {
                    if contrast == .increased { shape.stroke(Color.primary.opacity(0.55), lineWidth: 1) }
                }
        }
    }
}

extension View {
    /// Puts this view on Liquid Glass.
    func popoverGlass<S: Shape>(_ shape: S) -> some View {
        modifier(PopoverGlass(shape: shape))
    }
}

// MARK: - Cards

struct PopoverDivider: View {
    var body: some View { PopoverColor.divider.frame(height: 1) }
}

/// A glass card: an optional heading with the card's symbol, then its content.
struct PopoverCard<Content: View>: View {
    var title: String?
    var symbol: String?
    /// Off while the headset (or the part of it this card controls) isn't connected.
    var isAvailable = true
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(spacing: 8) {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 20)
                    }
                    Text(title)
                        .font(PopoverFont.title)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            // Dims what's on the glass, not the glass itself.
            content
                .disabled(!isAvailable)
                .opacity(isAvailable ? 1 : 0.45)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .popoverGlass(RoundedRectangle(cornerRadius: PopoverStyle.cardRadius, style: .continuous))
    }
}

/// Small capsule with a colored dot under the header, e.g. "● Connected".
struct PopoverStatusPill: View {
    let text: String
    let isActive: Bool

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(isActive ? Color.green : Color.secondary)
                .frame(width: 6, height: 6)
            Text(text)
        }
        .font(.caption)
        .foregroundStyle(PopoverColor.secondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(PopoverColor.wash, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// A line with a warning triangle (or a checkmark), e.g. "Connect the headset to use EQ."
struct PopoverNotice: View {
    let text: String
    var isWarning = true

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isWarning ? Color.orange : Color.green)
            Text(text)
                .foregroundStyle(PopoverColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(PopoverFont.note)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Controls

/// Glass button under the cards.
struct PopoverFooterButton: View {
    let title: String
    let symbol: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(PopoverFont.footerIcon)
                    .foregroundStyle(isOn ? Color.accentColor : PopoverColor.secondary)
                Text(title)
                    .font(PopoverFont.footer)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(PopoverColor.secondary)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Thick Control Center style slider: a white fill with a glyph inside and a round knob at its end.
struct FaderSlider: View {
    @Binding var value: Double
    let symbol: String
    var isMuted = false
    /// Clicking the glyph (for example to mute); nil makes it part of the track.
    var onIconTap: (() -> Void)?

    @Environment(\.isEnabled) private var isEnabled
    private let height: CGFloat = 24

    var body: some View {
        GeometryReader { proxy in
            let travel = max(proxy.size.width - height, 1)
            let fillWidth = height + CGFloat(min(max(value, 0), 1)) * travel
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.12))
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(isMuted ? 0.55 : 1))
                    .frame(width: fillWidth)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 0.5)
                    .frame(width: height, height: height)
                    .offset(x: fillWidth - height)
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(0.65))
                    .frame(width: height + 8, height: height)
            }
            .compositingGroup()
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    let level = min(max(Double((drag.location.x - height / 2) / travel), 0), 1)
                    if level != value { value = level }
                },
                isEnabled: isEnabled
            )
        }
        .frame(height: height)
        .overlay(alignment: .leading) {
            if let onIconTap {
                Button(action: onIconTap) {
                    Color.clear
                        .frame(width: height + 8, height: height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityValue("\(Int((value * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + 0.1, 1)
            case .decrement: value = max(value - 0.1, 0)
            @unknown default: break
            }
        }
    }
}

// MARK: - Tabs

/// The tabs in a glass capsule, each a solid icon over its name. The one picked sits in a pill
/// sunk into the bar. Pressing lifts the pill off as a glass lens that follows the pointer,
/// colors and enlarges what it passes over, and sinks into the tab it's let go on.
/// Moves the same with Reduce Motion on, by choice: it's small and only follows the pointer.
struct PopoverTabBar: View {
    @Binding var selection: PanelTab

    @StateObject private var lens = LensMotion()
    @State private var width: CGFloat = 0
    /// Also turns off when a press is cut short.
    @GestureState private var isPressed = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    private let tabs = PanelTab.allCases
    private static let height: CGFloat = 44
    private static let inset: CGFloat = 4
    /// How far the lens may reach past the tabs on each side.
    private static let overflow = CGSize(width: 24, height: 16)

    private var slot: CGFloat { width / CGFloat(tabs.count) }

    var body: some View {
        ZStack {
            pill
            if !reduceTransparency, lens.state.lift > 0.01 { glass }
            items
            buttons
        }
        .frame(height: Self.height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            width = $0
            lens.place(at: middle(of: selection))
        }
        .padding(Self.inset)
        .background { Color.clear.popoverGlass(Capsule()) }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .updating($isPressed) { _, isPressed, _ in isPressed = true }
                .onChanged { lens.hold(at: min(max($0.location.x - Self.inset, slot / 2), width - slot / 2)) }
                .onEnded { selection = tab(at: $0.location.x - Self.inset) }
        )
        .onChange(of: isPressed) { _, isPressed in
            if !isPressed { lens.release(to: middle(of: selection)) }
        }
        .onChange(of: selection) { _, tab in lens.release(to: middle(of: tab)) }
        // Closing the popover in the middle of a press never ends the press, and the view stays
        // alive for the next time.
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.didCloseNotification)) { _ in
            lens.place(at: middle(of: selection))
        }
        .zIndex(1)  // the lens reaches over the card below
    }

    // MARK: Layers, from the bottom up

    /// Where the picked tab rests. Makes way for the glass as the lens lifts off.
    private var pill: some View {
        Capsule()
            .fill(Color.black.opacity(colorScheme == .dark ? 0.5 : 0.08))
            .opacity(reduceTransparency ? 1 : 1 - min(max(lens.state.lift, 0), 1))
            .frame(width: lensSize.width, height: lensSize.height)
            .position(x: lens.state.center, y: Self.height / 2)
    }

    /// System glass, so it follows the Liquid Glass slider in System Settings by itself.
    private var glass: some View {
        Color.clear
            .frame(width: lensSize.width, height: lensSize.height)
            .glassEffect(.clear.tint(colorScheme == .dark ? .black.opacity(0.35) : nil), in: Capsule())
            .overlay {
                if contrast == .increased { Capsule().stroke(Color.primary.opacity(0.55), lineWidth: 1) }
            }
            .opacity(min(max(lens.state.lift * 2, 0), 1))
            .position(x: lens.state.center, y: Self.height / 2)
    }

    /// The icons and names, drawn over the glass: a high Liquid Glass setting frosts whatever
    /// is under it, so the lens' coloring, enlarging and bent edge are drawn here instead.
    private var items: some View {
        let state = lens.state, lensSize = lensSize, slot = slot
        let bend = reduceTransparency ? 0 : min(max(state.lift, 0), 1)
        let enlarged = 1 + 0.17 * max(state.lift, 0)
        return Canvas { context, _ in
            context.translateBy(x: Self.overflow.width, y: Self.overflow.height)
            let middle = CGPoint(x: state.center, y: Self.height / 2)
            func capsule(inset: CGFloat) -> Path {
                let size = CGSize(width: max(lensSize.width - inset * 2, 0), height: max(lensSize.height - inset * 2, 0))
                return Path(roundedRect: CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2,
                                                width: size.width, height: size.height),
                            cornerRadius: size.height / 2, style: .continuous)
            }
            func place(_ index: Int, _ size: CGSize, scale: CGFloat = 1) -> CGRect {
                CGRect(x: (CGFloat(index) + 0.5) * slot - size.width * scale / 2,
                       y: middle.y - size.height * scale / 2, width: size.width * scale, height: size.height * scale)
            }
            func drawText(_ context: GraphicsContext, picked: Bool) {
                for (index, tab) in tabs.enumerated() {
                    guard let item = context.resolveSymbol(id: ItemID(tab: tab, picked: picked)) else { continue }
                    context.draw(item, in: place(index, item.size))
                }
            }
            let pictures = tabs.map { tab in
                var picture = context.resolve(Self.pictures[tab] ?? Image(systemName: tab.symbol))
                picture.shading = .color(.accentColor)
                return picture
            }
            func drawPictures(_ context: GraphicsContext) {
                for (index, picture) in pictures.enumerated() {
                    context.draw(picture, in: place(index, picture.size, scale: enlarged))
                }
            }

            var outside = context
            outside.clip(to: capsule(inset: 0), options: .inverse)
            drawText(outside, picked: false)

            let rim = 10 * bend
            var inside = context
            inside.clip(to: capsule(inset: rim))
            if state.lift == 0 { drawText(inside, picked: true) } else { drawPictures(inside) }

            // The rim bends light like the edge of a thick lens: the closer to the edge, the
            // further in it shows, so what's under it curls. Drawn as thin rings, each enlarged a
            // bit more than the last. Less so up and down, where a still lens should stay clear.
            let rings = rim > 1 ? 28 : 0
            let ringWidth = rim / 28
            for ring in 0..<rings {
                let depth = ringWidth * CGFloat(ring)
                var band = capsule(inset: depth)
                band.addPath(capsule(inset: depth + ringWidth + 0.1))
                let bent = pow(1 - depth / rim, 2) * bend
                let half = CGSize(width: lensSize.width / 2 - depth, height: lensSize.height / 2 - depth)
                guard half.width > 20, half.height > 14 else { continue }
                var edge = context
                edge.clip(to: band, style: FillStyle(eoFill: true))
                edge.translateBy(x: middle.x, y: middle.y)
                edge.scaleBy(x: half.width / (half.width - 13 * bent), y: half.height / (half.height - 7 * bent))
                edge.translateBy(x: -middle.x, y: -middle.y)
                drawPictures(edge)
            }
        } symbols: {
            ForEach(tabs) { tab in
                Self.item(tab).foregroundStyle(PopoverColor.text).tag(ItemID(tab: tab, picked: false))
                // The accent color from System Settings.
                Self.item(tab).foregroundStyle(Color.accentColor).tag(ItemID(tab: tab, picked: true))
            }
        }
        .padding(.horizontal, -Self.overflow.width)
        .padding(.vertical, -Self.overflow.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct ItemID: Hashable {
        let tab: PanelTab
        let picked: Bool
    }

    /// The items as stencils, for the lens to draw at ever-changing sizes. As text, each size
    /// would leave its own glyphs in the system's font cache for good: 60 MB after a few clicks.
    private static let pictures: [PanelTab: Image] = {
        let scale: CGFloat = 4  // sharp when enlarged on a Retina screen
        return Dictionary(uniqueKeysWithValues: PanelTab.allCases.compactMap { tab in
            let renderer = ImageRenderer(content: item(tab).foregroundStyle(.black))
            renderer.scale = scale
            return renderer.cgImage.map {
                (tab, Image(decorative: $0, scale: scale).renderingMode(.template).interpolation(.high))
            }
        })
    }()

    private static func item(_ tab: PanelTab) -> some View {
        VStack(spacing: 3) {
            Image(systemName: tab.symbol)
                .font(PopoverFont.tabIcon)
                .symbolVariant(.fill)
                .frame(height: 20)
            Text(tab.title).font(PopoverFont.tabTitle)
        }
    }

    /// What is clicked, and what VoiceOver and the keyboard use.
    private var buttons: some View {
        HStack(spacing: 0) {
            ForEach(tabs) { tab in
                Button { selection = tab } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(tab == selection ? .isSelected : [])
            }
        }
    }

    // MARK: Geometry

    /// The pill at rest, taller than the bar when lifted, long and flat when moving fast.
    private var lensSize: CGSize {
        let lift = lens.state.lift, stretch = lens.state.stretch * min(max(lift, 0), 1)
        let lifted = CGSize(width: slot * 1.08, height: 64)
        let moving = CGSize(width: slot * 1.2, height: 58)
        func mix(_ rest: CGFloat, _ lifted: CGFloat, _ moving: CGFloat) -> CGFloat {
            max(rest + (lifted - rest) * lift + (moving - lifted) * stretch, 0)
        }
        return CGSize(width: mix(slot, lifted.width, moving.width),
                      height: mix(Self.height, lifted.height, moving.height))
    }

    private func middle(of tab: PanelTab) -> CGFloat {
        (CGFloat(tabs.firstIndex(of: tab) ?? 0) + 0.5) * slot
    }

    /// The tab under a point of the bar, or the nearest one beside it.
    private func tab(at x: CGFloat) -> PanelTab {
        guard width > 0 else { return selection }
        let index = Int((x / width * CGFloat(tabs.count)).rounded(.down))
        return tabs[min(max(index, 0), tabs.count - 1)]
    }
}
