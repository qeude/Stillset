import Foundation

public struct StableStateDetector: Sendable {
    public let minimumStableDuration: TimeInterval
    public let minimumCandidateDuration: TimeInterval
    /// Slow drags and crossfades barely change between two frames, so they are measured over this window.
    private let slowMotionWindow: TimeInterval = 0.1
    /// Slow motion that lasts longer is an animated background, not a transition: the screen behind it is still captured.
    private let maximumTransitionDuration: TimeInterval = 2
    private var motionAnalyzer = MotionAnalyzer()
    private let frameSelector = RepresentativeFrameSelector()
    /// Frames since the last fast motion, starting with the newest one that is at least `slowMotionWindow` old.
    private var recentFrames: [Frame] = []
    private var slowMotionStart: TimeInterval?
    private var stableStart: TimeInterval?
    private var bestFrame: Frame?
    private var bestScore: Float = -.infinity
    private var bestStability: Float = 0
    private var candidateConfirmed = false

    public init(minimumStableDuration: TimeInterval = 0.16, minimumCandidateDuration: TimeInterval = 0.04) {
        self.minimumStableDuration = minimumStableDuration
        self.minimumCandidateDuration = minimumCandidateDuration
    }

    public mutating func consume(_ frame: Frame) -> StateCandidate? {
        let previousFrame = recentFrames.last
        let sample = motionAnalyzer.sample(current: frame, previous: previousFrame)
        let isMoving = StabilityAnalyzer.isMoving(sample)
        if isMoving {
            recentFrames.removeAll(keepingCapacity: true)
            slowMotionStart = nil
        }
        recentFrames.append(frame)
        while recentFrames.count > 1, frame.timestamp - recentFrames[1].timestamp + 0.000_001 >= slowMotionWindow {
            recentFrames.removeFirst()
        }

        if isMoving || isInTransition(frame) {
            return finish(until: previousFrame?.timestamp ?? frame.timestamp)
        }
        if stableStart == nil { stableStart = frame.timestamp }
        let start = stableStart ?? frame.timestamp
        let score = frameSelector.score(frame: frame, motion: sample, secondsFromTransition: frame.timestamp - start)
        if score > bestScore {
            bestScore = score
            bestFrame = frame
            bestStability = max(0, 1 - sample.globalEnergy)
        }
        if frame.timestamp - start + 0.000_001 >= minimumStableDuration { candidateConfirmed = true }
        return nil
    }

    private mutating func isInTransition(_ frame: Frame) -> Bool {
        guard let reference = recentFrames.first,
              StabilityAnalyzer.isSlowlyMoving(motionAnalyzer.drift(current: frame, anchor: reference)) else {
            slowMotionStart = nil
            return false
        }
        let start = slowMotionStart ?? frame.timestamp
        slowMotionStart = start
        return frame.timestamp - start < maximumTransitionDuration
    }

    public mutating func finish() -> StateCandidate? {
        finish(until: recentFrames.last?.timestamp ?? 0)
    }

    private mutating func finish(until end: TimeInterval) -> StateCandidate? {
        defer {
            stableStart = nil
            bestFrame = nil
            bestScore = -.infinity
            bestStability = 0
            candidateConfirmed = false
        }
        guard let start = stableStart, let frame = bestFrame, end - start + 0.000_001 >= minimumCandidateDuration else { return nil }
        return StateCandidate(interval: start..<max(start, end), frame: frame, stabilityScore: bestStability, isConfirmed: candidateConfirmed)
    }
}
