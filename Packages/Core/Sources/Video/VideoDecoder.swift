import Accelerate
import AVFoundation
import CoreImage
import CoreVideo
import Foundation

public enum AnalysisStage: String, Sendable, Equatable {
    case decoding = "Analyzing every frame"
    case exporting = "Exporting screenshots"
    case annotating = "Recognizing screens"
    case complete = "Export complete"
    case cancelled = "Cancelled"
}

public struct AnalysisProgress: Sendable {
    public let stage: AnalysisStage
    public let fraction: Double
    public let detail: String

    public init(stage: AnalysisStage, fraction: Double, detail: String) {
        self.stage = stage
        self.fraction = fraction
        self.detail = detail
    }
}

public enum VideoDecoder {
    public static func decode(
        url: URL,
        work: ProcessingLane = .standalone(),
        previewRequest: @escaping @Sendable () -> PreviewRequest? = { PreviewRequest() },
        onFrames: @Sendable ([Frame]) async throws -> Void,
        onProgress: @Sendable (AnalysisProgress) async throws -> Void,
        onPrepared: @Sendable (TimeInterval) async throws -> Void = { _ in }
    ) async throws -> TimeInterval {
        let recording = try await work.perform { try await RecordingReader(url: url) }
        try await onPrepared(recording.duration)
        var frameCount = 0
        var lastProgressTime: TimeInterval = -.infinity
        try await recording.read(previewRequest: previewRequest) { frames in
            try Task.checkCancellation()
            try await onFrames(frames)
            frameCount += frames.count
            if let timestamp = frames.last?.timestamp, timestamp - lastProgressTime >= 0.25 {
                let fraction = recording.duration > 0 ? min(0.99, max(0, timestamp / recording.duration)) : 0
                try await onProgress(AnalysisProgress(stage: .decoding, fraction: fraction,
                    detail: String(localized: "\(frameCount.formatted()) frames analyzed", bundle: .module)))
                lastProgressTime = timestamp
            }
        }
        guard frameCount > 0 else { throw VideoAnalysisError.noVideoFrames }
        return recording.duration
    }

    /// Maps standard 90-degree preferredTrackTransforms to vImageRotate90_Planar8 rotation constants (0, 1, 2, 3).
    /// Note: in top-left (y-down) pixel buffers, vImage rotation 1 matches CoreImage's (0, 1, -1, 0) and rotation 3 matches (0, -1, 1, 0).
    static func quarterTurns(for t: CGAffineTransform) -> UInt8? {
        let eps: CGFloat = 0.01
        if abs(t.a - 1) < eps && abs(t.b) < eps && abs(t.c) < eps && abs(t.d - 1) < eps { return 0 }
        if abs(t.a) < eps && abs(t.b - 1) < eps && abs(t.c + 1) < eps && abs(t.d) < eps { return 1 }
        if abs(t.a + 1) < eps && abs(t.b) < eps && abs(t.c) < eps && abs(t.d + 1) < eps { return 2 }
        if abs(t.a) < eps && abs(t.b + 1) < eps && abs(t.c - 1) < eps && abs(t.d) < eps { return 3 }
        return nil
    }
}

/// Core Image contexts are thread-safe.
struct FrameProxyGenerator: @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let grayColorSpace = CGColorSpaceCreateDeviceGray()
    private let rgbColorSpace = CGColorSpaceCreateDeviceRGB()

    /// Smaller recordings keep the exact Core Image path.
    static func scalesLuma(width: Int, height: Int) -> Bool { min(width, height) > 0 && max(width, height) > 400 }

    /// Fast CPU NEON path: scales the NV12 Y (luma) plane directly via vImage without a Metal/CIContext round-trip.
    func makeFrameFromNV12(pixelBuffer: CVPixelBuffer, rotation: UInt8, timestamp: TimeInterval) -> Frame? {
        guard CVPixelBufferGetPlaneCount(pixelBuffer) >= 1 else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return nil }
        let srcWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let srcHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let srcRowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        guard Self.scalesLuma(width: srcWidth, height: srcHeight) else { return nil }
        let isFullRange = CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange

        let longSide = CGFloat(max(srcWidth, srcHeight))
        let scale = min(1, 400 / longSide)
        let scaledW = max(1, Int((CGFloat(srcWidth) * scale).rounded()))
        let scaledH = max(1, Int((CGFloat(srcHeight) * scale).rounded()))

        let converted = isFullRange ? UnsafeMutablePointer<UInt8>.allocate(capacity: srcWidth * srcHeight) : nil
        defer { converted?.deallocate() }
        if let converted {
            LumaKernels.convertToVideoRange(base.assumingMemoryBound(to: UInt8.self), rowBytes: srcRowBytes,
                                            width: srcWidth, height: srcHeight, into: converted)
        }
        var srcBuf = vImage_Buffer(data: converted.map(UnsafeMutableRawPointer.init) ?? base, height: vImagePixelCount(srcHeight),
                                   width: vImagePixelCount(srcWidth), rowBytes: converted == nil ? srcRowBytes : srcWidth)
        var scaled = Data(count: scaledW * scaledH)
        let scaleErr = scaled.withUnsafeMutableBytes { dstBytes -> vImage_Error in
            guard let dstBase = dstBytes.baseAddress else { return kvImageNullPointerArgument }
            var dstBuf = vImage_Buffer(data: dstBase, height: vImagePixelCount(scaledH),
                                       width: vImagePixelCount(scaledW), rowBytes: scaledW)
            return vImageScale_Planar8(&srcBuf, &dstBuf, nil, vImage_Flags(kvImageNoFlags))
        }
        guard scaleErr == kvImageNoError else { return nil }

        if rotation == 0 {
            var frame = Frame(timestamp: timestamp, width: scaledW, height: scaledH, luma: scaled,
                              sourceAspectRatio: Double(srcWidth) / Double(srcHeight))
            // ponytail: rotated recordings are compared by brightness only.
            if CVPixelBufferGetPlaneCount(pixelBuffer) == 2, let plane = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) {
                var source = vImage_Buffer(data: plane, height: vImagePixelCount(CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)),
                                           width: vImagePixelCount(CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)),
                                           rowBytes: CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1))
                frame.chroma = Self.cellColors(&source, columns: LocalChangeTracker.cells(scaledW), rows: LocalChangeTracker.cells(scaledH))
            }
            return frame
        }
        let rotatedW = (rotation % 2 == 1) ? scaledH : scaledW
        let rotatedH = (rotation % 2 == 1) ? scaledW : scaledH
        var rotated = Data(count: rotatedW * rotatedH)
        let rotErr = scaled.withUnsafeMutableBytes { srcBytes -> vImage_Error in
            rotated.withUnsafeMutableBytes { dstBytes -> vImage_Error in
                guard let s = srcBytes.baseAddress, let d = dstBytes.baseAddress else { return kvImageNullPointerArgument }
                var sBuf = vImage_Buffer(data: s, height: vImagePixelCount(scaledH), width: vImagePixelCount(scaledW), rowBytes: scaledW)
                var dBuf = vImage_Buffer(data: d, height: vImagePixelCount(rotatedH), width: vImagePixelCount(rotatedW), rowBytes: rotatedW)
                return vImageRotate90_Planar8(&sBuf, &dBuf, rotation, 0, vImage_Flags(kvImageNoFlags))
            }
        }
        guard rotErr == kvImageNoError else { return nil }
        let outSrcW = (rotation % 2 == 1) ? srcHeight : srcWidth
        let outSrcH = (rotation % 2 == 1) ? srcWidth : srcHeight
        return Frame(timestamp: timestamp, width: rotatedW, height: rotatedH, luma: rotated,
                     sourceAspectRatio: Double(outSrcW) / Double(outSrcH))
    }

    /// Cb and Cr of each cell, averaged from an interleaved plane.
    static func cellColors(_ plane: inout vImage_Buffer, columns: Int, rows: Int) -> [UInt8]? {
        var colors = [UInt8](repeating: 0, count: columns * rows * 2)
        let error = colors.withUnsafeMutableBytes { bytes in
            var destination = vImage_Buffer(data: bytes.baseAddress, height: vImagePixelCount(rows), width: vImagePixelCount(columns), rowBytes: columns * 2)
            return vImageScale_CbCr8(&plane, &destination, nil, vImage_Flags(kvImageDoNotTile))
        }
        return error == kvImageNoError ? colors : nil
    }

    func makeFrame(image: CIImage, timestamp: TimeInterval) -> Frame? {
        let bounds = image.extent.integral
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let longSide = max(bounds.width, bounds.height)
        let scale = min(1, 400 / longSide)
        let width = max(1, Int((bounds.width * scale).rounded()))
        let height = max(1, Int((bounds.height * scale).rounded()))
        let translated = image.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
        let scaled = translated.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        var luma = Data(count: width * height)
        luma.withUnsafeMutableBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            context.render(
                scaled,
                toBitmap: baseAddress,
                rowBytes: width,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                format: .L8,
                colorSpace: grayColorSpace
            )
        }
        return Frame(timestamp: timestamp, width: width, height: height, luma: luma, sourceAspectRatio: Double(bounds.width / bounds.height))
    }

    func makeColorPreview(image: CIImage, maximumPixelSize: Int) -> (width: Int, height: Int, pixels: Data)? {
        let bounds = image.extent.integral
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(1, CGFloat(maximumPixelSize) / max(bounds.width, bounds.height))
        let width = max(1, Int((bounds.width * scale).rounded()))
        let height = max(1, Int((bounds.height * scale).rounded()))
        let translated = image.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
        let scaled = translated.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        var pixels = Data(count: width * height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            context.render(
                scaled,
                toBitmap: baseAddress,
                rowBytes: width * 4,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                format: .RGBA8,
                colorSpace: rgbColorSpace
            )
        }
        return (width, height, pixels)
    }
}

public enum VideoAnalysisError: LocalizedError {
    case noVideoTrack
    case noVideoFrames
    case noStableStates
    case cannotReadVideo

    public var errorDescription: String? {
        switch self {
        case .noVideoTrack: String(localized: "This recording has no video track.", bundle: .module)
        case .noVideoFrames: String(localized: "No video frames could be decoded.", bundle: .module)
        case .noStableStates: String(localized: "No stable screen states were detected.", bundle: .module)
        case .cannotReadVideo: String(localized: "The video could not be decoded.", bundle: .module)
        }
    }
}
