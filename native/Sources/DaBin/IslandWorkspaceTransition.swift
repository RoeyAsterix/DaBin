import Foundation

/// Both directions travel the same route. Progress is zero at the perch and
/// one at the open workspace. The clock also works before the first CA commit.
struct IslandWorkspaceTransition {
    // The workspace starts accepting input when this handoff finishes.
    static let openDuration: TimeInterval = 0.32
    static let closeDuration: TimeInterval = 0.38
    static let expansionStart = 0.16

    let started: TimeInterval
    let start: Double
    let end: Double
    let duration: TimeInterval
    private let initialVisibility: Double

    init(opening: Bool, at now: TimeInterval, previous: Self?, presentedProgress: Double?,
         fullDuration: TimeInterval) {
        started = now
        start = presentedProgress ?? previous?.progress(at: now) ?? (opening ? 0 : 1)
        end = opening ? 1 : 0
        if let previous { initialVisibility = previous.visibility(at: start) } else { initialVisibility = 1 }
        duration = abs(end - start) * fullDuration
    }

    func progress(at time: TimeInterval) -> Double {
        guard duration > 0 else { return end }
        return start + (end - start) * min(1, max(0, (time - started) / duration))
    }

    /// A fixed set of poses is submitted to Core Animation once. Reversals
    /// reuse the same interior samples, including on high-refresh displays.
    var stops: [Double] {
        let knots = (1..<32).map { Double($0) / 32 }.filter { $0 > min(start, end) && $0 < max(start, end) }
        return [start] + (start <= end ? knots : Array(knots.reversed())) + [end]
    }

    func visibility(at progress: Double) -> Double {
        if end == 1 {
            return initialVisibility + (1 - initialVisibility) * Self.ease(progress - start, from: 0, to: 0.14)
        }
        let initialFade = Self.ease(start, from: 0, to: 0.14)
        guard initialFade > 0 else { return 0 }
        return initialVisibility * Self.ease(progress, from: 0, to: 0.14) / initialFade
    }

    static func ease(_ progress: Double, from lower: Double, to upper: Double) -> Double {
        let t = min(1, max(0, (progress - lower) / (upper - lower)))
        return t * t * (3 - 2 * t)
    }
}
