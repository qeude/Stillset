@preconcurrency import AVFoundation
import CoreImage
import Foundation
import Synchronization

/// Decodes every frame of a recording in timestamp order and turns it into an analysis proxy.
struct RecordingReader: @unchecked Sendable {
    private static let batchSize = 8
    /// Full-size frames wait for their proxy in these batches, so more would only hold memory.
    private static let maximumBatchesInFlight = 4
    private static let maximumQueuedBytes = 256 << 20
    private static let previewInterval = Duration.milliseconds(125)

    let duration: TimeInterval
    // The asset and the track are only read, which AVFoundation allows from any thread.
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private let transform: CGAffineTransform
    private let pixelFormat: OSType
    private let queueCapacity: Int

    init(url: URL) async throws {
        asset = AVURLAsset(url: url)
        let seconds = try await asset.load(.duration).seconds
        duration = seconds.isFinite ? max(0, seconds) : 0
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoAnalysisError.noVideoTrack
        }
        self.track = track
        let formats: [CMFormatDescription]
        (transform, formats) = try await track.load(.preferredTransform, .formatDescriptions)
        pixelFormat = Self.pixelFormat(formats: formats, transform: transform)
        // 4:2:0 pixels take a byte and a half.
        let batchBytes = formats.map { Int($0.dimensions.width) * Int($0.dimensions.height) * 3 / 2 }.max().map { $0 * Self.batchSize } ?? 1
        queueCapacity = max(1, min(64, Self.maximumQueuedBytes / max(1, batchBytes)))
    }

    /// The recording's own luma range. iPhones record full range, and asking the decoder for video range adds a
    /// conversion that takes longer than the decoding. `FrameProxyGenerator` converts the luma instead.
    static func pixelFormat(formats: [CMFormatDescription], transform: CGAffineTransform) -> OSType {
        let isFullRange = !formats.isEmpty && formats.allSatisfy {
            let extensions = CMFormatDescriptionGetExtensions($0) as? [CFString: Any] ?? [:]
            return extensions[kCMFormatDescriptionExtension_FullRangeVideo] as? Bool == true
                && (extensions[kCMFormatDescriptionExtension_BitsPerComponent] as? Int ?? 8) == 8
                && FrameProxyGenerator.scalesLuma(width: Int($0.dimensions.width), height: Int($0.dimensions.height))
        }
        return isFullRange && VideoDecoder.quarterTurns(for: transform) != nil
            ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    /// The decoder runs ahead of `onFrames`: it would otherwise stay idle whenever the analysis or an export is busy.
    func read(previewRequest: @escaping @Sendable () -> PreviewRequest?, onFrames: ([Frame]) async throws -> Void) async throws {
        let queue = FrameQueue(capacity: queueCapacity)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                do {
                    try await decode(previewRequest: previewRequest, into: queue)
                    await queue.finish()
                } catch { await queue.finish(throwing: error) }
            }
            do {
                while let frames = try await queue.next() { try await onFrames(frames) }
            } catch {
                group.cancelAll()
                await queue.finish(throwing: CancellationError())
                throw error
            }
        }
    }

    private func decode(previewRequest: @Sendable () -> PreviewRequest?, into queue: FrameQueue) async throws {
        let generator = FrameProxyGenerator()
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(pixelFormat)
        ])
        // The copy AVFoundation makes by default blurs the chroma on M6 chips, and the exports reuse these pixels.
        output.alwaysCopiesSampleData = false
        let provider = reader.outputProvider(for: output)
        try reader.start()
        var lastPreview: ContinuousClock.Instant?
        var rendering: [Task<[Frame], Never>] = []
        while true {
            var batch = DecodedBatch()
            while batch.pixels.count < Self.batchSize, let sample = try await provider.next() {
                try Task.checkCancellation()
                let time = sample.presentationTimeStamp.seconds
                guard time.isFinite else { continue }
                sample.withUnsafeSampleBuffer { buffer in
                    if let pixels = CMSampleBufferGetImageBuffer(buffer) { batch.pixels.append((pixels, time)) }
                }
            }
            guard !batch.pixels.isEmpty else { break }
            if lastPreview.map({ $0.duration(to: .now) >= Self.previewInterval }) ?? true, let request = previewRequest() {
                batch.preview = request
                lastPreview = .now
            }
            let decoded = batch
            rendering.append(Task { await render(decoded, generator: generator) })
            if rendering.count == Self.maximumBatchesInFlight { try await queue.send(rendering.removeFirst().value) }
        }
        for batch in rendering { try await queue.send(batch.value) }
        guard reader.status == .completed else {
            try Task.checkCancellation()
            throw reader.error ?? VideoAnalysisError.cannotReadVideo
        }
    }

    /// Scales a batch on several cores. The last frame carries the color preview, if one is due.
    private func render(_ batch: DecodedBatch, generator: FrameProxyGenerator) async -> [Frame] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let rotation = VideoDecoder.quarterTurns(for: transform)
                let frames = Mutex([Frame?](repeating: nil, count: batch.pixels.count))
                DispatchQueue.concurrentPerform(iterations: batch.pixels.count) { index in
                    let (pixels, time) = batch.pixels[index]
                    var frame = rotation.flatMap { generator.makeFrameFromNV12(pixelBuffer: pixels, rotation: $0, timestamp: time) }
                        ?? generator.makeFrame(image: image(pixels), timestamp: time)
                    if index == batch.pixels.count - 1, let request = batch.preview, let proxy = frame,
                       let preview = generator.makeColorPreview(image: image(pixels), maximumPixelSize: request.maximumPixelSize) {
                        frame = Frame(timestamp: time, width: proxy.width, height: proxy.height,
                            luma: proxy.luma, sourceAspectRatio: proxy.sourceAspectRatio,
                            previewWidth: preview.width, previewHeight: preview.height, previewRGBA: preview.pixels)
                        frame?.chroma = proxy.chroma
                    }
                    frame?.original = OriginalFrame(pixels)
                    let rendered = frame
                    frames.withLock { $0[index] = rendered }
                }
                continuation.resume(returning: frames.withLock { $0 }.compactMap(\.self))
            }
        }
    }

    private func image(_ pixels: CVPixelBuffer) -> CIImage {
        CIImage(cvPixelBuffer: pixels).transformed(by: transform)
    }
}

/// Decoded frames that wait for their proxy. Nothing writes to the pixels anymore.
private struct DecodedBatch: @unchecked Sendable {
    var pixels: [(CVPixelBuffer, TimeInterval)] = []
    var preview: PreviewRequest?
}

/// Hands frames to the analysis in order. A full queue suspends the decoder, which bounds the pixels in memory.
private actor FrameQueue {
    private let capacity: Int
    private var batches: [[Frame]] = []
    private var completion: Result<Void, Error>?
    private var consumer: CheckedContinuation<Void, Never>?
    private var producer: CheckedContinuation<Void, Never>?

    init(capacity: Int) { self.capacity = capacity }

    func send(_ frames: [Frame]) async throws {
        while batches.count >= capacity, completion == nil {
            await withCheckedContinuation { producer = $0 }
        }
        // Only the consumer can complete the queue while the decoder still sends.
        guard completion == nil else { throw CancellationError() }
        batches.append(frames)
        resumeConsumer()
    }

    func next() async throws -> [Frame]? {
        while batches.isEmpty, completion == nil {
            await withCheckedContinuation { consumer = $0 }
        }
        guard !batches.isEmpty else {
            try completion?.get()
            return nil
        }
        let frames = batches.removeFirst()
        producer?.resume()
        producer = nil
        return frames
    }

    func finish(throwing error: Error? = nil) {
        guard completion == nil else { return }
        completion = error.map { .failure($0) } ?? .success(())
        producer?.resume()
        producer = nil
        resumeConsumer()
    }

    private func resumeConsumer() {
        consumer?.resume()
        consumer = nil
    }
}
