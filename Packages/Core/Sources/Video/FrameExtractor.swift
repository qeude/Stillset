@preconcurrency import AVFoundation
import CoreGraphics
import Darwin
import Foundation
import Synchronization
import VideoToolbox

/// Provides single original frames, with as little work as possible for the media engine that the analysis also uses.
///
/// It skips the frames nothing refers to and starts faster than `AVAssetImageGenerator`, for the same pixels.
/// Recordings that need a rotation, a crop or a color conversion are not supported: the caller uses the generator.
struct FrameExtractor: @unchecked Sendable {
    // The asset and the track are only read, which AVFoundation allows from any thread.
    private let asset: AVAsset
    private let track: AVAssetTrack
    private let offset: CMTime

    init?(asset: AVAsset, track: AVAssetTrack) async throws {
        // A second decoder hangs next to the analysis on the virtualized video decoder.
        guard !Self.isVirtualMachine, try await track.load(.canProvideSampleCursors), try await Self.plainFormat(of: track) != nil,
              let offset = try await track.timelineOffset() else { return nil }
        self.asset = asset
        self.track = track
        self.offset = offset
    }

    /// The track's only format, when its decoded pixels need no rotation, crop or color conversion.
    static func plainFormat(of track: AVAssetTrack) async throws -> CMFormatDescription? {
        let (formats, transform, size) = try await track.load(.formatDescriptions, .preferredTransform, .naturalSize)
        guard transform.isIdentity, formats.count == 1, let format = formats.first, isSupported(format, size: size) else { return nil }
        return format
    }

    private static func isSupported(_ format: CMFormatDescription, size: CGSize) -> Bool {
        let codecs: [CMFormatDescription.MediaSubType] = [.h264, .hevc]
        guard codecs.contains(format.mediaSubType),
              CGFloat(format.dimensions.width) == size.width, CGFloat(format.dimensions.height) == size.height else { return false }
        let extensions = CMFormatDescriptionGetExtensions(format) as? [CFString: Any] ?? [:]
        func isStandard(_ key: CFString, _ value: CFString) -> Bool {
            extensions[key].map { $0 as? String == value as String } ?? true
        }
        let ratio = extensions[kCMFormatDescriptionExtension_PixelAspectRatio] as? [CFString: Int] ?? [:]
        let hasSquarePixels = ratio[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing] == ratio[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing]
        return (extensions[kCMFormatDescriptionExtension_BitsPerComponent] as? Int ?? 8) == 8
            && hasSquarePixels
            && extensions[kCMFormatDescriptionExtension_ICCProfile] == nil
            && isStandard(kCMFormatDescriptionExtension_ColorPrimaries, kCMFormatDescriptionColorPrimaries_ITU_R_709_2)
            && isStandard(kCMFormatDescriptionExtension_TransferFunction, kCMFormatDescriptionTransferFunction_ITU_R_709_2)
            && isStandard(kCMFormatDescriptionExtension_YCbCrMatrix, kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2)
    }

    private static let isVirtualMachine: Bool = {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &value, &size, nil, 0) == 0 && value == 1
    }()

    /// Nil when the frame cannot be decoded this way.
    func image(at time: CMTime) async throws -> CGImage? {
        try await pixelBuffer(at: time).flatMap { pixels in
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
            return image
        }
    }

    private func pixelBuffer(at time: CMTime) async throws -> CVPixelBuffer? {
        let isCancelled = CancellationFlag()
        let decoded = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: decode(time - offset, isCancelled: isCancelled))
                }
            }
        } onCancel: { isCancelled.set() }
        try Task.checkCancellation()
        return decoded.pixels
    }

    private func decode(_ time: CMTime, isCancelled: CancellationFlag) -> DecodedPixels {
        let result = DecodedPixels()
        guard let target = cursor(at: time), let cursors = dependencies(of: target) else { return result.failure }
        let generator = AVSampleBufferGenerator(asset: asset, timebase: nil)
        var session: VTDecompressionSession?
        defer { session.map(VTDecompressionSessionInvalidate) }
        for (index, cursor) in cursors.enumerated() {
            guard !isCancelled.isSet else { return result.failure }
            let request = AVSampleBufferRequest(start: cursor)
            request.maxSampleCount = 1
            guard let sample = try? generator.makeSampleBuffer(for: request) else { return result.failure }
            if session == nil {
                guard let format = sample.formatDescription else { return result.failure }
                session = makeSession(format)
            }
            guard let session else { return result.failure }
            let isTarget = index == cursors.count - 1
            let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample,
                flags: isTarget ? [._EnableAsynchronousDecompression] : [._EnableAsynchronousDecompression, ._DoNotOutputFrame],
                infoFlagsOut: nil) { status, _, buffer, _, _ in
                result.record(status: status, buffer: isTarget ? buffer : nil)
            }
            guard status == noErr else { return result.failure }
        }
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) }
        return result
    }

    private func makeSession(_ format: CMFormatDescription) -> VTDecompressionSession? {
        var session: VTDecompressionSession?
        VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil, imageBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA
        ] as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
        return session
    }

    /// The frame on screen at `time`, or nil outside the recording: AVFoundation would clamp the time to its ends.
    private func cursor(at time: CMTime) -> AVSampleCursor? {
        // Rounding can put the requested time just before its frame.
        let tolerance = CMTime(value: 2, timescale: 1_000)
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: time),
              time >= cursor.presentationTimeStamp - tolerance,
              let next = cursor.copy() as? AVSampleCursor else { return nil }
        guard next.stepInPresentationOrder(byCount: 1) == 1 else {
            return time <= cursor.presentationTimeStamp + tolerance ? cursor : nil
        }
        return time >= next.presentationTimeStamp - tolerance ? next : cursor
    }

    /// The samples to decode for `target`, in decode order: from its sync sample, without the frames nothing refers to.
    private func dependencies(of target: AVSampleCursor) -> [AVSampleCursor]? {
        guard let cursor = target.copy() as? AVSampleCursor else { return nil }
        let targetTime = target.presentationTimeStamp
        var cursors = [target]
        while true {
            let isSync = cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue
            // In an open GOP, a frame shown before its sync sample also refers to the previous GOP.
            if isSync, cursor.presentationTimeStamp <= targetTime { break }
            guard cursor.stepInDecodeOrder(byCount: -1) == -1 else { return nil }
            let dependency = cursor.currentSampleDependencyInfo
            let isDroppable = dependency.sampleIndicatesWhetherItHasDependentSamples.boolValue
                && !dependency.sampleHasDependentSamples.boolValue
            if cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue || !isDroppable {
                guard let copy = cursor.copy() as? AVSampleCursor else { return nil }
                cursors.append(copy)
            }
        }
        // Frames shown before the first sync sample refer to a GOP that is not decoded, and nothing here needs them.
        let start = cursor.presentationTimeStamp
        return cursors.reversed().filter { $0.presentationTimeStamp >= start }
    }
}

extension AVAssetTrack {
    /// What to add to a media time to get the asset's time. Nil when the edits do more than shift the media.
    func timelineOffset() async throws -> CMTime? {
        let mappings = try await load(.segments).filter { !$0.isEmpty }.map(\.timeMapping)
        guard mappings.count == 1, let mapping = mappings.first,
              mapping.source.duration == mapping.target.duration else { return nil }
        return mapping.target.start - mapping.source.start
    }
}

private final class CancellationFlag: Sendable {
    private let flag = Atomic(false)
    var isSet: Bool { flag.load(ordering: .relaxed) }
    func set() { flag.store(true, ordering: .relaxed) }
}

/// Written by the decoder's callback thread, read once every frame is out.
private final class DecodedPixels: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?
    private var failed = false

    var pixels: CVPixelBuffer? { lock.withLock { failed ? nil : buffer } }

    var failure: DecodedPixels {
        lock.withLock { failed = true }
        return self
    }

    func record(status: OSStatus, buffer: CVPixelBuffer?) {
        lock.withLock {
            failed = failed || status != noErr
            self.buffer = buffer ?? self.buffer
        }
    }
}
