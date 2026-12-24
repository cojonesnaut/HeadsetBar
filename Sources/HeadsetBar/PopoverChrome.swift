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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            if reduceTransparency {
                Color(nsColor: .windowBackgroundColor)
            } else {
                colorScheme == .dark ? Color.black.opacity(0.4) : Color.white.opacity(0.45)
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

/// The tabs in a glass capsule, each a solid icon over its name. A dark pill sunk into the
/// glass slides to the one picked, and can be dragged there too.
struct PopoverTabBar: View {
    @Binding var selection: PanelTab

    /// Where the pointer holds the pill, from the left of the first tab.
    @State private var held: CGFloat?
    @State private var width: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private let tabs = PanelTab.allCases
    private static let inset: CGFloat = 4
    private static let slide = Animation.spring(response: 0.42, dampingFraction: 0.8)

    var body: some View {
        let shown = held.map(tab(at:)) ?? selection
        HStack(spacing: 0) {
            ForEach(tabs) { tab in button(tab, isSelected: tab == shown) }
        }
        .background(alignment: .leading) { pill }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .padding(Self.inset)
        .popoverGlass(Capsule())
        .simultaneousGesture(
            DragGesture(minimumDistance: 5)
                .onChanged { held = $0.location.x - Self.inset }
                .onEnded {
                    selection = tab(at: $0.location.x - Self.inset)
                    held = nil
                }
        )
    }

    private func button(_ tab: PanelTab, isSelected: Bool) -> some View {
        Button { selection = tab } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.symbol)
                    .font(PopoverFont.tabIcon)
                    .symbolVariant(.fill)
                    .frame(height: 20)
                    .accessibilityHidden(true)
                Text(tab.title).font(PopoverFont.tabTitle)
            }
            // The accent color from System Settings.
            .foregroundStyle(isSelected ? Color.accentColor : PopoverColor.text)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var pill: some View {
        let slot = width / CGFloat(tabs.count)
        let resting = CGFloat(tabs.firstIndex(of: selection) ?? 0) * slot
        let x = held.map { min(max($0 - slot / 2, 0), max(width - slot, 0)) } ?? resting
        return Capsule()
            .fill(Color.black.opacity(colorScheme == .dark ? 0.5 : 0.08))
            .frame(width: slot)
            .offset(x: x)
            // Only the pill: switching tabs also resizes the popover, and animating
            // the icons along with it would make them bounce.
            .animation(reduceMotion ? nil : held == nil ? Self.slide : .interactiveSpring, value: x)
    }

    /// The tab under a point of the bar, or the nearest one beside it.
    private func tab(at x: CGFloat) -> PanelTab {
        guard width > 0 else { return selection }
        let index = Int((x / width * CGFloat(tabs.count)).rounded(.down))
        return tabs[min(max(index, 0), tabs.count - 1)]
    }
}
