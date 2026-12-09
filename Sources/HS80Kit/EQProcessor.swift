import Foundation
import os

/// Real-time 10-band EQ for stereo, non-interleaved Float32 audio.
/// `update` may be called from any thread; `process` runs on the audio thread and never
/// blocks or allocates.
public final class EQProcessor {
    private static let bands = EQSettings.frequencies.count
    private static let channels = 2

    private let sampleRate: Double
    private let lock = OSAllocatedUnfairLock()
    private let pending = UnsafeMutablePointer<Biquad>.allocate(capacity: bands)
    private let active = UnsafeMutablePointer<Biquad>.allocate(capacity: bands)
    private var pendingPreamp: Float = 1, activePreamp: Float = 1
    private var pendingBypass = true, activeBypass = true
    private var pendingDirty = false
    private let state = UnsafeMutablePointer<Float>.allocate(capacity: channels * bands * 2)

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        pending.initialize(repeating: Biquad(), count: Self.bands)
        active.initialize(repeating: Biquad(), count: Self.bands)
        state.initialize(repeating: 0, count: Self.channels * Self.bands * 2)
    }

    deinit {
        pending.deallocate(); active.deallocate(); state.deallocate()
    }

    public func update(enabled: Bool, gains: [Double]) {
        let flat = gains.allSatisfy { $0 == 0 }
        let filters = (0..<Self.bands).map { Biquad.band(index: $0, gainDB: $0 < gains.count ? gains[$0] : 0, sampleRate: sampleRate) }
        // Automatic headroom: lower the level by the curve's real peak, so loud audio doesn't clip.
        // (Neighbouring bands overlap, so the peak can be higher than the biggest single slider.)
        let preamp = Float(pow(10, -max(0, Biquad.peakGainDB(of: filters, sampleRate: sampleRate)) / 20))
        lock.withLock {
            for i in 0..<Self.bands { pending[i] = filters[i] }
            pendingPreamp = preamp
            pendingBypass = !enabled || flat
            pendingDirty = true
        }
    }

    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        lock.withLockIfAvailable {
            if pendingDirty {
                active.update(from: pending, count: Self.bands)
                activePreamp = pendingPreamp
                if activeBypass && !pendingBypass { state.update(repeating: 0, count: Self.channels * Self.bands * 2) }
                activeBypass = pendingBypass
                pendingDirty = false
            }
        }
        guard !activeBypass else { return }
        run(left, frames: frames, channel: 0)
        run(right, frames: frames, channel: 1)
    }

    private func run(_ buf: UnsafeMutablePointer<Float>, frames: Int, channel: Int) {
        let z = state + channel * Self.bands * 2
        let pre = activePreamp
        for f in 0..<frames {
            var x = buf[f] * pre
            for b in 0..<Self.bands {
                let q = active[b]
                let y = q.b0 * x + z[b * 2]
                z[b * 2] = q.b1 * x - q.a1 * y + z[b * 2 + 1]
                z[b * 2 + 1] = q.b2 * x - q.a2 * y
                x = y
            }
            buf[f] = x
        }
    }
}
