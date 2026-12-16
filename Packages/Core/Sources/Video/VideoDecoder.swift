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
        let source = try await work.perform { VideoFrameSource() }
        let duration = try await work.perform { try await source.prepare(url) }
        try await onPrepared(duration)
        var frameCount = 0
        var lastProgressTime: TimeInterval = -.infinity
        while let frames = try await work.perform({ try await source.next(previewRequest: previewRequest) }) {
            try Task.checkCancellation()
            try await onFrames(frames)
            frameCount += frames.count
            if let timestamp = frames.last?.timestamp, timestamp - lastProgressTime >= 0.25 {
                let fraction = duration > 0 ? min(0.99, max(0, timestamp / duration)) : 0
                try await onProgress(AnalysisProgress(stage: .decoding, fraction: fraction,
                    detail: String(localized: "\(frameCount.formatted()) frames analyzed", bundle: .module)))
                lastProgressTime = timestamp
            }
        }
        guard frameCount > 0 else { throw VideoAnalysisError.noVideoFrames }
        return duration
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

private actor VideoFrameSource {
    private var reader: AVAssetReader?
    private var provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>?
    private var transform = CGAffineTransform.identity
    private let generator = FrameProxyGenerator()
    private var lastColor: ContinuousClock.Instant?

    func prepare(_ url: URL) async throws -> TimeInterval {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoAnalysisError.noVideoTrack
        }
        transform = try await track.load(.preferredTransform)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        ])
        provider = reader.outputProvider(for: output)
        try reader.start()
        self.reader = reader
        return duration.isFinite ? max(0, duration) : 0
    }

    func next(previewRequest: @Sendable () -> PreviewRequest?) async throws -> [Frame]? {
        guard let reader, let provider else { throw VideoAnalysisError.cannotReadVideo }
        let transform = transform
        let rotation = VideoDecoder.quarterTurns(for: transform)
        let colorEligible = lastColor.map { $0.duration(to: .now) >= .milliseconds(125) } ?? true
        let activePreviewRequest = colorEligible ? previewRequest() : nil
        var frames: [Frame] = []
        frames.reserveCapacity(8)
        var lastPreviewImage: CIImage?
        while frames.count < 8, let sample = try await provider.next() {
            try Task.checkCancellation()
            let timestamp = sample.presentationTimeStamp.seconds
            guard timestamp.isFinite else { continue }
            let extracted: (Frame?, CIImage?) = sample.withUnsafeSampleBuffer { buffer in
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(buffer) else { return (nil, nil) }
                let frame: Frame?
                if let rotation, let fast = generator.makeFrameFromNV12(pixelBuffer: pixelBuffer, rotation: rotation, timestamp: timestamp) {
                    frame = fast
                } else {
                    let ciImage = CIImage(cvPixelBuffer: pixelBuffer).transformed(by: transform)
                    frame = generator.makeFrame(image: ciImage, timestamp: timestamp)
                }
                let previewImage = activePreviewRequest != nil ? CIImage(cvPixelBuffer: pixelBuffer).transformed(by: transform) : nil
                return (frame, previewImage)
            }
            if let frame = extracted.0 {
                frames.append(frame)
                if let previewImage = extracted.1 { lastPreviewImage = previewImage }
            }
        }
        if frames.isEmpty {
            guard reader.status == .completed else {
                try Task.checkCancellation()
                throw reader.error ?? VideoAnalysisError.cannotReadVideo
            }
            return nil
        }
        if let request = activePreviewRequest, let index = frames.indices.last, let previewImage = lastPreviewImage,
           let preview = generator.makeColorPreview(image: previewImage, maximumPixelSize: request.maximumPixelSize) {
            let frame = frames[index]
            frames[index] = Frame(timestamp: frame.timestamp, width: frame.width, height: frame.height,
                luma: frame.luma, sourceAspectRatio: frame.sourceAspectRatio,
                previewWidth: preview.width, previewHeight: preview.height, previewRGBA: preview.pixels)
            lastColor = .now
        }
        return frames
    }
}

private struct VideoSample: Sendable {
    let timestamp: TimeInterval
    let image: CIImage
}

struct FrameProxyGenerator {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let grayColorSpace = CGColorSpaceCreateDeviceGray()
    private let rgbColorSpace = CGColorSpaceCreateDeviceRGB()

    fileprivate func makeFrames(from samples: [VideoSample], previewRequest: @Sendable () -> PreviewRequest?,
                    lastColor: ContinuousClock.Instant?) throws -> [Frame] {
        var frames: [Frame] = []
        for sample in samples {
            try Task.checkCancellation()
            if let frame = makeFrame(image: sample.image, timestamp: sample.timestamp) { frames.append(frame) }
        }
        let eligible = lastColor.map { $0.duration(to: .now) >= .milliseconds(125) } ?? true
        if eligible, let request = previewRequest(), let index = frames.indices.last, let sample = samples.last,
           let preview = makeColorPreview(image: sample.image, maximumPixelSize: request.maximumPixelSize) {
            let frame = frames[index]
            frames[index] = Frame(timestamp: frame.timestamp, width: frame.width, height: frame.height,
                luma: frame.luma, sourceAspectRatio: frame.sourceAspectRatio,
                previewWidth: preview.width, previewHeight: preview.height, previewRGBA: preview.pixels)
        }
        return frames
    }

    /// Fast CPU NEON path: scales the NV12 Y (luma) plane directly via vImage without a Metal/CIContext round-trip.
    func makeFrameFromNV12(pixelBuffer: CVPixelBuffer, rotation: UInt8, timestamp: TimeInterval) -> Frame? {
        guard CVPixelBufferGetPlaneCount(pixelBuffer) >= 1 else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return nil }
        let srcWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let srcHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let srcRowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        // Use fast NEON vImage downscaling for real HD/Retina recordings (>400px); keep exact CoreImage path for tiny fixtures.
        guard srcWidth > 0, srcHeight > 0, max(srcWidth, srcHeight) > 400 else { return nil }

        let longSide = CGFloat(max(srcWidth, srcHeight))
        let scale = min(1, 400 / longSide)
        let scaledW = max(1, Int((CGFloat(srcWidth) * scale).rounded()))
        let scaledH = max(1, Int((CGFloat(srcHeight) * scale).rounded()))

        var srcBuf = vImage_Buffer(data: base, height: vImagePixelCount(srcHeight),
                                   width: vImagePixelCount(srcWidth), rowBytes: srcRowBytes)
        var scaled = Data(count: scaledW * scaledH)
        let scaleErr = scaled.withUnsafeMutableBytes { dstBytes -> vImage_Error in
            guard let dstBase = dstBytes.baseAddress else { return kvImageNullPointerArgument }
            var dstBuf = vImage_Buffer(data: dstBase, height: vImagePixelCount(scaledH),
                                       width: vImagePixelCount(scaledW), rowBytes: scaledW)
            return vImageScale_Planar8(&srcBuf, &dstBuf, nil, vImage_Flags(kvImageNoFlags))
        }
        guard scaleErr == kvImageNoError else { return nil }

        if rotation == 0 {
            return Frame(timestamp: timestamp, width: scaledW, height: scaledH, luma: scaled,
                         sourceAspectRatio: Double(srcWidth) / Double(srcHeight))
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
