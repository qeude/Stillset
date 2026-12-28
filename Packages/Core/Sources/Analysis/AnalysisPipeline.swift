import Foundation

public enum AnalysisPipeline {
    public static func run(
        url: URL,
        work: ProcessingLane = .standalone(),
        previewRequest: @escaping @Sendable () -> PreviewRequest? = { PreviewRequest() },
        onProgress: @Sendable (AnalysisProgress) async throws -> Void,
        onAnalyzedFrames: @Sendable ([Frame]) async throws -> Void = { _ in },
        onPrepared: @Sendable (TimeInterval) async throws -> Void = { _ in },
        onDetectedScreens: @Sendable ([UIState]) async throws -> Void = { _ in }
    ) async throws -> AnalysisResult {
        let accumulator = CandidateAccumulator()
        let duration = try await VideoDecoder.decode(url: url, work: work, previewRequest: previewRequest, onFrames: { frames in
            let detected = try await work.perform { await accumulator.consume(frames) }
            if !detected.isEmpty { try await onDetectedScreens(detected) }
            // Callers may keep these frames, but not their large original pixels.
            try await onAnalyzedFrames(frames.map { frame in
                var frame = frame
                frame.original = nil
                return frame
            })
        }, onProgress: onProgress, onPrepared: onPrepared)
        let (states, finalStates) = try await work.perform { await accumulator.finish() }
        if !finalStates.isEmpty { try await onDetectedScreens(finalStates) }
        guard !states.isEmpty else { throw VideoAnalysisError.noStableStates }
        try await onProgress(AnalysisProgress(stage: .complete, fraction: 1, detail: String(localized: "\(states.count.formatted()) screenshots ready", bundle: .module)))
        try Task.checkCancellation()
        return AnalysisResult(sourceURL: url, duration: duration, states: states)
    }
}

private actor CandidateAccumulator {
    private var detector = StableStateDetector()
    private var states: [UIState] = []

    func consume(_ frames: [Frame]) -> [UIState] {
        let previousCount = states.count
        for frame in frames {
            for candidate in detector.consume(frame) { append(candidate) }
        }
        return Array(states.dropFirst(previousCount))
    }

    func finish() -> (all: [UIState], final: [UIState]) {
        let previousCount = states.count
        for candidate in detector.finish() { append(candidate) }
        return (states, Array(states.dropFirst(previousCount)))
    }

    private func append(_ candidate: StateCandidate) {
        var state = UIState(
            interval: candidate.interval,
            representativeTimestamp: candidate.frame.timestamp,
            stabilityScore: candidate.stabilityScore
        )
        state.original = candidate.frame.original
        states.append(state)
    }
}
