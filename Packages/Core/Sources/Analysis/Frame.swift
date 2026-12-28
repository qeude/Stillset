import CoreVideo
import Foundation

public struct Frame: Sendable {
    public let timestamp: TimeInterval
    public let width: Int
    public let height: Int
    public let sourceAspectRatio: Double
    public let luma: Data
    public let previewWidth: Int?
    public let previewHeight: Int?
    public let previewRGBA: Data?
    /// Mean Cb and Cr of each cell of `LocalChangeTracker`, when the recording provides them.
    var chroma: [UInt8]?
    /// The decoded pixels, until an export takes them.
    var original: OriginalFrame?

    public init(
        timestamp: TimeInterval,
        width: Int,
        height: Int,
        luma: Data,
        sourceAspectRatio: Double? = nil,
        previewWidth: Int? = nil,
        previewHeight: Int? = nil,
        previewRGBA: Data? = nil
    ) {
        self.timestamp = timestamp
        self.width = width
        self.height = height
        self.sourceAspectRatio = sourceAspectRatio ?? Double(width) / Double(max(1, height))
        self.luma = luma
        self.previewWidth = previewWidth
        self.previewHeight = previewHeight
        self.previewRGBA = previewRGBA
    }
}

/// Decoded pixels at the recording's size, which nothing writes to. They are large, so the export that takes them
/// also releases them.
final class OriginalFrame: @unchecked Sendable {
    private let lock = NSLock()
    private var pixels: CVPixelBuffer?

    init(_ pixels: CVPixelBuffer) { self.pixels = pixels }

    func take() -> CVPixelBuffer? {
        lock.withLock {
            defer { pixels = nil }
            return pixels
        }
    }
}

public struct MotionSample: Sendable {
    public let timestamp: TimeInterval
    public let globalEnergy: Float
    public let movingAreaRatio: Float
    public let regionalEnergy: [Float]

    public init(timestamp: TimeInterval, globalEnergy: Float, movingAreaRatio: Float, regionalEnergy: [Float]) {
        self.timestamp = timestamp
        self.globalEnergy = globalEnergy
        self.movingAreaRatio = movingAreaRatio
        self.regionalEnergy = regionalEnergy
    }
}

public struct StateCandidate: Sendable {
    public let interval: Range<TimeInterval>
    public let frame: Frame
    public let stabilityScore: Float
    public let isConfirmed: Bool

    public init(interval: Range<TimeInterval>, frame: Frame, stabilityScore: Float, isConfirmed: Bool) {
        self.interval = interval
        self.frame = frame
        self.stabilityScore = stabilityScore
        self.isConfirmed = isConfirmed
    }
}
