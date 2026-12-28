import Foundation

public struct RepresentativeFrameSelector: Sendable {
    public init() {}

    public func score(frame: Frame, motion: MotionSample, secondsFromTransition: TimeInterval) -> Float {
        let motionPenalty = min(1, motion.globalEnergy * 4 + motion.movingAreaRatio)
        let edgeSharpness = sharpness(of: frame)
        let transitionPenalty = secondsFromTransition < 0.08 ? Float(0.25) : 0
        return edgeSharpness * 0.65 + (1 - motionPenalty) * 0.35 - transitionPenalty
    }

    private func sharpness(of frame: Frame) -> Float {
        guard frame.width > 2, frame.height > 2, frame.luma.count == frame.width * frame.height else { return 0 }
        return frame.luma.withUnsafeBytes { rawBytes in
            guard let bytes = rawBytes.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            let (laplacianSum, laplacianSquaredSum) = LumaKernels.laplacian(bytes, width: frame.width, height: frame.height)
            let count = (frame.width - 2) * (frame.height - 2)
            let mean = Double(laplacianSum) / Double(count)
            let variance = max(0, Double(laplacianSquaredSum) / Double(count) - mean * mean)
            return Float(min(1, variance / 2200))
        }
    }
}
