import Foundation

struct RimMotion {
    private static let idleSpeed = 0.0
    private static let responseSpeed = 31.0
    static let coastDuration = 1.25
    static let welcomeDuration = 0.68

    private var start: TimeInterval
    private var angle = 0.0
    private var startSpeed = idleSpeed
    private var targetSpeed = idleSpeed
    private var duration = 1.0
    private var welcomeStart: TimeInterval?
    private var settledWelcomeAngle = 0.0

    init(at time: TimeInterval) {
        start = time
    }

    mutating func setResponding(_ responding: Bool, at time: TimeInterval) {
        let nextSpeed = responding ? Self.responseSpeed : Self.idleSpeed
        guard nextSpeed != targetSpeed else { return }
        let current = rotation(at: time)
        angle = current.angle.truncatingRemainder(dividingBy: 360)
        startSpeed = current.speed
        targetSpeed = nextSpeed
        start = time
        duration = responding ? 0.48 : Self.coastDuration
    }

    mutating func welcome(at time: TimeInterval) {
        settledWelcomeAngle += welcomeRotation(at: time)
        settledWelcomeAngle.formTruncatingRemainder(dividingBy: 360)
        welcomeStart = time
    }

    func sample(at time: TimeInterval) -> (angle: Double, glow: Double) {
        let current = rotation(at: time)
        let position = current.angle + settledWelcomeAngle + welcomeRotation(at: time)
        let intensity = (current.speed - Self.idleSpeed) / (Self.responseSpeed - Self.idleSpeed)
        let progress = welcomeProgress(at: time)
        return (position.truncatingRemainder(dividingBy: 360), max(intensity, 4 * progress * (1 - progress)))
    }

    private func rotation(at time: TimeInterval) -> (angle: Double, speed: Double) {
        let elapsed = max(0, time - start)
        let progress = min(elapsed / duration, 1)
        let difference = targetSpeed - startSpeed
        let speed = startSpeed + difference * progress * progress * (3 - 2 * progress)
        // Integrate the eased speed so that changing speed keeps the current angle.
        let distance = startSpeed * elapsed
            + difference * (duration * pow(progress, 3) * (1 - progress / 2) + max(0, elapsed - duration))
        return (angle + distance, speed)
    }

    private func welcomeProgress(at time: TimeInterval) -> Double {
        guard let welcomeStart else { return 1 }
        return min(max(0, (time - welcomeStart) / Self.welcomeDuration), 1)
    }

    private func welcomeRotation(at time: TimeInterval) -> Double {
        guard welcomeStart != nil else { return 0 }
        let progress = welcomeProgress(at: time)
        return 88 * progress * progress * (3 - 2 * progress)
    }
}
