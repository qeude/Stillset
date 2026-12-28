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
    private var changes = LocalChangeTracker()
    private var current: Pause?
    /// What the screen shows after a local change that is not confirmed yet.
    private var pending: Pause?
    private var pendingStart: Frame?

    private struct Pause: Sendable {
        let start: TimeInterval
        var end: TimeInterval
        var best: Frame
        var score: Float
        var stability: Float

        mutating func offer(_ frame: Frame, score: Float, stability: Float) {
            end = frame.timestamp
            guard score > self.score else { return }
            (best, self.score, self.stability) = (frame, score, stability)
        }
    }

    /// The first pause may still settle, for example while a title fades in, before it becomes the reference.
    private let referenceDelay: TimeInterval = 0.16
    private let maximumReferenceDelay: TimeInterval = 1
    /// A change right before a transition is a state, but the highlight of the tapped button is not.
    /// It counts from the moment the change stopped moving, about 100 ms after it appeared.
    private let minimumFinalChangeDuration: TimeInterval = 0.2

    public init(minimumStableDuration: TimeInterval = 0.16, minimumCandidateDuration: TimeInterval = 0.04) {
        self.minimumStableDuration = minimumStableDuration
        self.minimumCandidateDuration = minimumCandidateDuration
    }

    /// Returns the pauses that ended with this frame: none, one, or two when a local change came just before a transition.
    public mutating func consume(_ frame: Frame) -> [StateCandidate] {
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
        changes.observe(frame, earlier: recentFrames.count > 1 ? recentFrames.first : nil)
        func score(from start: TimeInterval) -> Float {
            frameSelector.score(frame: frame, motion: sample, secondsFromTransition: frame.timestamp - start)
        }
        let stability = max(0, 1 - sample.globalEnergy)
        guard let state = current else {
            current = Pause(start: frame.timestamp, end: frame.timestamp, best: frame, score: score(from: frame.timestamp), stability: stability)
            return []
        }
        if !changes.hasReference {
            current?.offer(frame, score: score(from: state.start), stability: stability)
            let age = frame.timestamp - state.start
            if age >= maximumReferenceDelay || age >= referenceDelay && changes.isQuiet(at: frame.timestamp, for: slowMotionWindow) {
                changes.setReference(frame)
                // The sharpest frame may date from before the screen settled.
                if let best = current?.best, LocalChangeTracker.differences(best, frame)?.isEmpty == false {
                    current?.best = frame
                    current?.score = score(from: state.start)
                    current?.stability = stability
                }
            }
            return []
        }
        switch changes.compare(frame) {
        case .same:
            pending = nil
            current?.offer(frame, score: score(from: state.start), stability: stability)
        case .changing:
            pending = nil
        case .changed(let quiet):
            // Keep the latest frame: the last letter typed may be too thin to restart the change.
            // It must also stay as it was when it seemed to stop, or it is still creeping.
            if let pendingStart, !changes.isStill(frame, since: pendingStart) {
                pending = nil
            }
            if pending == nil {
                pendingStart = frame
                pendingStart?.original = nil
            }
            let start = pending?.start ?? frame.timestamp
            pending = Pause(start: start, end: frame.timestamp, best: frame, score: score(from: start), stability: stability)
            guard quiet >= LocalChangeTracker.settleDuration, frame.timestamp - start >= minimumFinalChangeDuration else { break }
            current = pending
            pending = nil
            changes.setReference(frame)
            return [candidate(state)].compactMap(\.self)
        }
        return []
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

    public mutating func finish() -> [StateCandidate] {
        finish(until: recentFrames.last?.timestamp ?? 0)
    }

    private mutating func finish(until end: TimeInterval) -> [StateCandidate] {
        defer {
            current = nil
            pending = nil
            changes.endState()
        }
        guard var current else { return [] }
        guard let pending, end - pending.start + 0.000_001 >= minimumFinalChangeDuration else {
            current.end = max(current.end, end)
            return [candidate(current)].compactMap(\.self)
        }
        return [candidate(current), candidate(pending)].compactMap(\.self)
    }

    private func candidate(_ pause: Pause) -> StateCandidate? {
        let duration = pause.end - pause.start + 0.000_001
        guard duration >= minimumCandidateDuration else { return nil }
        return StateCandidate(interval: pause.start..<pause.end, frame: pause.best, stabilityScore: pause.stability,
                              isConfirmed: duration >= minimumStableDuration)
    }
}
