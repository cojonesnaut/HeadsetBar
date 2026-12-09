import Foundation

/// 10-band graphic EQ settings and the math that turns them into filters.
public struct EQSettings: Codable, Equatable {
    public static let frequencies: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public static let maxGain: Double = 12  // dB, both directions

    /// Saved preset that ships with the app (the curve the user tuned for the HS80).
    public static let exampleHS80 = CustomEQPreset(
        id: UUID(uuidString: "5B1D2C9E-0A88-4C3B-9E1F-48538030A001")!,
        name: "HS80",
        gains: [2, 3, 0, -2, -1, 0, 1, 1, 0, 0])

    public var enabled = false
    public var gains: [Double] = Array(repeating: 0, count: 10)
    /// The preset the curve came from; it stays selected while you fine-tune (shown as "edited").
    public var selected: EQPresetRef? = .builtIn(.flat)
    public var customPresets: [CustomEQPreset] = [exampleHS80]

    public init() {}

    // Missing keys fall back to defaults so settings from older versions still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = EQSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        gains = try c.decodeIfPresent([Double].self, forKey: .gains) ?? d.gains
        selected = try c.decodeIfPresent(EQPresetRef.self, forKey: .selected)
        customPresets = try c.decodeIfPresent([CustomEQPreset].self, forKey: .customPresets) ?? d.customPresets
        if gains.count != Self.frequencies.count { gains = d.gains }
    }

    public static func label(forBand i: Int) -> String {
        let f = frequencies[i]
        return f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))"
    }

    public func customPreset(_ id: UUID) -> CustomEQPreset? { customPresets.first { $0.id == id } }

    public func name(of ref: EQPresetRef) -> String? {
        switch ref {
        case .builtIn(let p): p.title
        case .custom(let id): customPreset(id)?.name
        }
    }

    public func gains(of ref: EQPresetRef) -> [Double]? {
        switch ref {
        case .builtIn(let p): p.gains
        case .custom(let id): customPreset(id)?.gains
        }
    }

    /// True when the bands no longer match the selected preset.
    public var isEdited: Bool {
        guard let selected, let g = gains(of: selected) else { return false }
        return g != gains
    }
}

public struct CustomEQPreset: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var gains: [Double]
    public init(id: UUID = UUID(), name: String, gains: [Double]) {
        self.id = id; self.name = name; self.gains = gains
    }
}

public enum EQPresetRef: Codable, Hashable {
    case builtIn(EQPreset)
    case custom(UUID)
}

public enum EQPreset: String, Codable, CaseIterable, Identifiable {
    case flat, bass, treble, vocal, fps, movie, rock, vshape, warm
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .flat: "Flat"
        case .bass: "Bass Boost"
        case .treble: "Treble Boost"
        case .vocal: "Voice"
        case .fps: "Footsteps"
        case .movie: "Movie"
        case .rock: "Rock"
        case .vshape: "V-Shape"
        case .warm: "Warm"
        }
    }
    //                                  32   64  125  250  500   1k   2k   4k   8k  16k
    public var gains: [Double] {
        switch self {
        case .flat:   [  0,   0,   0,   0,   0,   0,   0,   0,   0,   0]
        case .bass:   [  6,   5,   4,   2,   0,   0,   0,   0,   0,   0]
        case .treble: [  0,   0,   0,   0,   0,   1,   2,   4,   5,   5]
        case .vocal:  [ -3,  -2,  -1,   1,   3,   4,   3,   1,   0,  -1]
        case .fps:    [ -4,  -3,  -2,   0,   1,   2,   4,   4,   2,   0]
        case .movie:  [  4,   3,   1,   0,  -1,   0,   1,   2,   3,   2]
        case .rock:   [  4,   3,   1,  -1,  -2,   0,   2,   3,   4,   3]
        case .vshape: [  5,   4,   2,   0,  -2,  -2,   0,   2,   4,   5]
        case .warm:   [  3,   3,   2,   1,   0,  -1,  -2,  -2,  -3,  -3]
        }
    }
}

/// Biquad coefficients (normalised so a0 = 1), transposed direct form II.
struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0

    /// RBJ "Audio EQ Cookbook" peaking filter. Shelves at the ends sound more natural for 32 Hz / 16 kHz.
    static func band(index: Int, gainDB: Double, sampleRate: Double) -> Biquad {
        guard abs(gainDB) > 0.01 else { return Biquad() }
        let f0 = min(EQSettings.frequencies[index], sampleRate * 0.45)
        let A = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * f0 / sampleRate
        let cosw = cos(w0), sinw = sin(w0)
        let last = EQSettings.frequencies.count - 1
        var b0, b1, b2, a0, a1, a2: Double
        if index == 0 || index == last {
            let alpha = sinw / 2 * sqrt(2)  // shelf slope S = 1
            let sqA2a = 2 * sqrt(A) * alpha
            if index == 0 {  // low shelf
                b0 = A * ((A + 1) - (A - 1) * cosw + sqA2a)
                b1 = 2 * A * ((A - 1) - (A + 1) * cosw)
                b2 = A * ((A + 1) - (A - 1) * cosw - sqA2a)
                a0 = (A + 1) + (A - 1) * cosw + sqA2a
                a1 = -2 * ((A - 1) + (A + 1) * cosw)
                a2 = (A + 1) + (A - 1) * cosw - sqA2a
            } else {  // high shelf
                b0 = A * ((A + 1) + (A - 1) * cosw + sqA2a)
                b1 = -2 * A * ((A - 1) + (A + 1) * cosw)
                b2 = A * ((A + 1) + (A - 1) * cosw - sqA2a)
                a0 = (A + 1) - (A - 1) * cosw + sqA2a
                a1 = 2 * ((A - 1) - (A + 1) * cosw)
                a2 = (A + 1) - (A - 1) * cosw - sqA2a
            }
        } else {
            let q = 1.41  // one-octave bands
            let alpha = sinw / (2 * q)
            b0 = 1 + alpha * A; b1 = -2 * cosw; b2 = 1 - alpha * A
            a0 = 1 + alpha / A; a1 = -2 * cosw; a2 = 1 - alpha / A
        }
        return Biquad(b0: Float(b0 / a0), b1: Float(b1 / a0), b2: Float(b2 / a0), a1: Float(a1 / a0), a2: Float(a2 / a0))
    }

    /// Gain in dB at `frequency`.
    func gainDB(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        let (c1, s1, c2, s2) = (cos(w), sin(w), cos(2 * w), sin(2 * w))
        // H(e^jw) = (b0 + b1 e^-jw + b2 e^-2jw) / (1 + a1 e^-jw + a2 e^-2jw)
        let nr = Double(b0) + Double(b1) * c1 + Double(b2) * c2, ni = -(Double(b1) * s1 + Double(b2) * s2)
        let dr = 1 + Double(a1) * c1 + Double(a2) * c2, di = -(Double(a1) * s1 + Double(a2) * s2)
        return 10 * log10((nr * nr + ni * ni) / max(dr * dr + di * di, 1e-30))
    }

    /// Highest gain (dB) of a cascade of filters over the audible range.
    static func peakGainDB(of filters: [Biquad], sampleRate: Double) -> Double {
        let steps = 480, lo = log10(10.0), hi = log10(min(20000, sampleRate * 0.49))
        var peak = -Double.infinity
        for k in 0...steps {
            let f = pow(10, lo + (hi - lo) * Double(k) / Double(steps))
            peak = max(peak, filters.reduce(0) { $0 + $1.gainDB(at: f, sampleRate: sampleRate) })
        }
        return peak
    }
}
