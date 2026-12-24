import AppKit
import QuartzCore

/// Moves the tab bar's glass lens with springs, one step per screen refresh.
///
/// SwiftUI's own animations can't do this: the lens stretches with its actual speed, and a
/// click or drag can take it over at any moment without a jump. Nothing runs while it rests.
final class LensMotion: NSObject, ObservableObject {
    struct State: Equatable {
        /// Middle of the lens, from the left of the first tab.
        var center: CGFloat = 0
        /// 0 = resting pill sunk into the bar, 1 = glass lens lifted off it.
        var lift: CGFloat = 0
        /// 0 = still, 1 = flattened and drawn out by moving fast.
        var stretch: CGFloat = 0
    }

    @Published private(set) var state = State()

    private var center = Spring(), lift = Spring(), stretch = Spring()
    private var target: CGFloat = 0
    private var isHeld = false
    /// The lens has reached the pointer holding it, and from then on keeps up with it.
    private var isCaught = false
    private var link: CADisplayLink?
    private var lastStep: CFTimeInterval = 0

    /// Speed in points per second at which the lens is fully stretched.
    private static let fullStretchSpeed: CGFloat = 1100
    /// How long the lens takes from tab to tab. Longer is slower.
    private static let travelResponse: CGFloat = 0.29

    /// Puts the lens at rest somewhere at once.
    func place(at x: CGFloat) {
        stop()
        isHeld = false
        isCaught = false
        target = x
        center = Spring(value: x)
        lift = Spring()
        stretch = Spring()
        state = State(center: x)
    }

    /// The pointer holds the lens: lift it and follow.
    func hold(at x: CGFloat) {
        isHeld = true
        target = x
        start()
    }

    /// Lets go of the lens: it slides to `x` and sinks back into the bar.
    func release(to x: CGFloat) {
        isHeld = false
        isCaught = false
        target = x
        // Let go while moving fast, it would run past the tab and swing back.
        let distance = target - center.value, limit = 2 * .pi / Self.travelResponse * abs(distance)
        if center.speed * distance > 0 { center.speed = min(max(center.speed, -limit), limit) }
        start()
    }

    // MARK: Stepping

    private func start() {
        guard link == nil else { return }
        guard let link = NSScreen.main?.displayLink(target: self, selector: #selector(tick)) else {
            return place(at: target)
        }
        lastStep = CACurrentMediaTime()
        link.add(to: .main, forMode: .common)  // keeps going while the mouse button is down
        self.link = link
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        // A stall (sleep, a busy main thread) must not turn into one huge step.
        var remaining = min(now - lastStep, 0.05)
        lastStep = now
        while remaining > 0 {
            step(CGFloat(min(remaining, 1.0 / 240)))
            remaining -= 1.0 / 240
        }
        let restingLift: CGFloat = isHeld ? 1 : 0
        if center.isSettled(at: target, within: 0.1), lift.isSettled(at: restingLift, within: 0.002),
           stretch.isSettled(at: 0, within: 0.002) {
            center = Spring(value: target)
            lift = Spring(value: restingLift)
            stretch = Spring()
            stop()  // held still counts too: nothing to do until the pointer moves
        }
        state = State(center: center.value, lift: lift.value, stretch: stretch.value)
    }

    private func step(_ dt: CGFloat) {
        if isHeld, abs(center.value - target) < 8 { isCaught = true }
        center.step(to: target, response: isCaught ? 0.2 : Self.travelResponse, damping: 0.9, dt)
        let isMoving = abs(center.value - target) > 5 || abs(center.speed) > 60
        lift.step(to: isHeld || isMoving ? 1 : 0, response: 0.18, damping: 0.9, dt)
        let pull = min(abs(center.speed) / Self.fullStretchSpeed, 1)
        stretch.step(to: pull, response: 0.13, damping: 0.85, dt)
    }
}

private struct Spring {
    var value: CGFloat = 0
    var speed: CGFloat = 0

    /// `response` and `damping` mean the same as in SwiftUI's springs.
    mutating func step(to target: CGFloat, response: CGFloat, damping: CGFloat, _ dt: CGFloat) {
        let stiffness = 2 * .pi / response
        speed += (stiffness * stiffness * (target - value) - 2 * damping * stiffness * speed) * dt
        value += speed * dt
    }

    func isSettled(at target: CGFloat, within distance: CGFloat) -> Bool {
        abs(value - target) < distance && abs(speed) < distance * 20
    }
}
