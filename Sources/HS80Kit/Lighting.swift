import Foundation

public struct RGB: Codable, Equatable, Hashable {
    public var r: Double, g: Double, b: Double
    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    public static let white = RGB(1, 1, 1)
    public static let black = RGB(0, 0, 0)
    public func scaled(_ k: Double) -> RGB { RGB(r * k, g * k, b * k) }

    /// Linear blend: t = 0 gives self, t = 1 gives `other`.
    public func mixed(with other: RGB, _ t: Double) -> RGB {
        RGB(r + (other.r - r) * t, g + (other.g - g) * t, b + (other.b - b) * t)
    }

    /// h, s, v in 0...1
    public static func hsv(_ h: Double, _ s: Double, _ v: Double) -> RGB {
        let h6 = (h - floor(h)) * 6, i = Int(h6) % 6, f = h6 - floor(h6)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: return RGB(v, t, p)
        case 1: return RGB(q, v, p)
        case 2: return RGB(p, v, t)
        case 3: return RGB(p, q, v)
        case 4: return RGB(t, p, v)
        default: return RGB(v, p, q)
        }
    }
}

public enum LightingMode: String, Codable, CaseIterable, Identifiable {
    case off, solid, breathing, cycle, colorShift, colorPulse, gradient, watercolor, audio
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .off: "Off"
        case .solid: "Solid"
        case .breathing: "Breathe"
        case .cycle: "Rainbow"
        case .colorShift: "Color Shift"
        case .colorPulse: "Color Pulse"
        case .gradient: "Gradient"
        case .watercolor: "Watercolor"
        case .audio: "Audio Reactive"
        }
    }
    public var isAnimated: Bool { self != .solid && self != .off }
    /// Uses the single color picked from the swatches.
    public var usesColor: Bool { self == .solid || self == .breathing || self == .audio }
    /// Fades between two colors.
    public var usesTwoColors: Bool { self == .colorShift }
    /// Steps through the user's palette.
    public var usesPalette: Bool { self == .colorPulse || self == .gradient }
    /// Has a speed setting (audio follows the music instead).
    public var usesSpeed: Bool { isAnimated && self != .audio }
    /// Effects offered in the effect menu (on/off is a separate switch).
    public static let effects: [LightingMode] = [
        .solid, .breathing, .cycle, .colorShift, .colorPulse, .gradient, .watercolor, .audio,
    ]
}

public struct LightingSettings: Codable, Equatable {
    public static let maxPaletteColors = 5

    public var enabled = true
    public var mode: LightingMode = .solid
    public var color: RGB = .white
    public var secondColor: RGB = RGB(0, 0.3, 1)
    public var palette: [RGB] = [RGB(1, 0, 0), RGB(0, 1, 0), RGB(0, 0.3, 1)]
    public var brightness: Double = 1.0  // 0...1
    public var speed: Double = 0.5       // 0...1

    public init() {}

    // Missing keys fall back to defaults. Older versions had no `enabled` and used mode "off"
    // instead; that maps to enabled = false.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LightingSettings()
        mode = (try? c.decodeIfPresent(LightingMode.self, forKey: .mode)) ?? d.mode
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? (mode != .off)
        if mode == .off { mode = .solid }
        color = try c.decodeIfPresent(RGB.self, forKey: .color) ?? d.color
        secondColor = try c.decodeIfPresent(RGB.self, forKey: .secondColor) ?? d.secondColor
        palette = try c.decodeIfPresent([RGB].self, forKey: .palette) ?? d.palette
        if palette.count < 2 { palette = d.palette }
        brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? d.brightness
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? d.speed
    }

    /// True when the lighting needs redrawing continuously.
    public var isAnimating: Bool { enabled && mode.isAnimated }

    /// Color to show at time `t` (seconds). `audioLevel` (0...1) drives Audio Reactive.
    public func frame(at t: Double, audioLevel: Double = 0) -> RGB {
        guard enabled else { return .black }
        func lerp(_ slow: Double, _ fast: Double) -> Double { slow + (fast - slow) * speed }
        func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }

        switch mode {
        case .off:
            return .black

        case .solid:
            return color.scaled(brightness)

        case .breathing:
            let phase = 0.5 - 0.5 * cos(2 * .pi * t / lerp(6, 1.5))
            return color.scaled(brightness * phase)

        case .cycle:
            return RGB.hsv(t / lerp(20, 3), 1, brightness)

        case .colorShift:
            // Back and forth between the two colors.
            let f = 0.5 - 0.5 * cos(2 * .pi * t / lerp(8, 1.5))
            return color.mixed(with: secondColor, f).scaled(brightness)

        case .colorPulse:
            // Each pulse rises and falls in the next palette color, with a short dark gap.
            let period = lerp(3, 0.8)
            let n = Int(floor(t / period))
            let phase = t / period - floor(t / period)
            let envelope = pow(sin(.pi * min(phase / 0.85, 1)), 2)
            return palette[((n % palette.count) + palette.count) % palette.count].scaled(brightness * envelope)

        case .gradient:
            // Glide through the palette, looping back to the first color.
            let pos = t / lerp(6, 1)
            let i = Int(floor(pos)) % palette.count
            let f = smooth(pos - floor(pos))
            return palette[i].mixed(with: palette[(i + 1) % palette.count], f).scaled(brightness)

        case .watercolor:
            // Slow drift: a few unrelated sine waves steer hue, saturation and brightness,
            // so the colour wanders without an obvious repeating cycle.
            let s = lerp(0.25, 1.6)
            let hue = 0.07 * t * s + 0.22 * sin(0.29 * t * s) + 0.13 * sin(0.17 * t * s + 2.1)
            let sat = 0.72 + 0.22 * sin(0.21 * t * s + 0.7)
            let glow = 0.82 + 0.18 * sin(0.37 * t * s + 1.9)
            return RGB.hsv(hue, sat, brightness * glow)

        case .audio:
            // A faint glow when quiet, full brightness on loud moments.
            let level = min(max(audioLevel, 0), 1)
            return color.scaled(brightness * (0.06 + 0.94 * level))
        }
    }
}
