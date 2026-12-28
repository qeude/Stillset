@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import StillsetCore

@Suite(.timeLimit(.minutes(1)))
struct RecordingReaderTests {
    @Test func proxiesKeepTheOrderAndPixelsOfTheRecording() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("recording.mov")
        try await writeRecording(to: video, frameCount: 150)
        try await expectVideoRangeFrames(video, maximumDifference: 0)
    }

    /// Exports must keep the pixels and the color space of Apple's image generator, for every position in a GOP.
    @Test(.disabled(if: isVirtualMachine, "Requires a physical Mac"), arguments: [AVVideoCodecType.h264, .hevc])
    func extractedFramesMatchTheImageGenerator(codec: AVVideoCodecType) async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("recording.mov"), trimmed = folder.appendingPathComponent("trimmed.mov")
        try await writeRecording(to: video, frameCount: 120, codec: codec)
        let session = try #require(AVAssetExportSession(asset: AVURLAsset(url: video), presetName: AVAssetExportPresetPassthrough))
        session.timeRange = CMTimeRange(start: CMTime(value: 17, timescale: 30), end: CMTime(value: 111, timescale: 30))
        try await session.export(to: trimmed, as: .mov)
        for url in [video, trimmed] {
            let asset = AVURLAsset(url: url)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let extractor = try #require(try await FrameExtractor(asset: asset, track: track))
            let timescale = try await track.load(.naturalTimeScale)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            for index in [0, 1, 2, 13, 14, 28, 29, 30, 31, 32, 47, 59, 60, 88] {
                let time = ScreenshotExporter.extractionTime(for: Double(index) / 30, timescale: timescale)
                let expected = try await generator.image(at: time).image
                let image = try #require(try await extractor.image(at: time))
                #expect(image.colorSpace == expected.colorSpace)
                #expect(try rgba(image) == rgba(expected), "frame \(index) of \(url.lastPathComponent)")
            }
            // A stale timestamp must fail like the generator does, not return the last frame.
            #expect(try await extractor.image(at: CMTime(seconds: 9.5, preferredTimescale: timescale)) == nil)
        }
    }

    /// The export skips a second decoding only where this holds. A chip where it fails still exports exact images, slowly.
    @Test(.disabled(if: isVirtualMachine, "Requires a physical Mac"),
          arguments: [(AVVideoCodecType.h264, kCVPixelFormatType_32BGRA), (.hevc, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)])
    func analyzedPixelsGiveTheExportedImage(codec: AVVideoCodecType, pixelFormat: OSType) async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("recording.mov")
        try await writeRecording(to: video, frameCount: 90, codec: codec, pixelFormat: pixelFormat)
        let asset = AVURLAsset(url: video)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let converter = FrameConverter(format: format)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let collector = FrameCollector()
        try await RecordingReader(url: video).read(previewRequest: { nil }) { await collector.append($0) }
        let frames = await collector.frames
        for index in [0, 1, 17, 44, 89] {
            let expected = try await generator.image(at: CMTime(value: Int64(index), timescale: 30)).image
            let pixels = try #require(frames[index].original?.take())
            let image = try #require(converter.image(from: pixels))
            #expect(image.colorSpace == expected.colorSpace)
            #expect(try rgba(image) == rgba(expected), "frame \(index)")
        }
    }

    /// The rotation is not part of the format, so what was verified on an upright recording says nothing here.
    @Test(.disabled(if: isVirtualMachine, "Requires a physical Mac")) func aRotatedRecordingIsExportedUpright() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for transform in [CGAffineTransform.identity, CGAffineTransform(rotationAngle: .pi).translatedBy(x: -480, y: -640)] {
            let video = folder.appendingPathComponent("\(UUID().uuidString).mov")
            try await writeRecording(to: video, frameCount: 60, transform: transform)
            let collector = FrameCollector()
            try await RecordingReader(url: video).read(previewRequest: { nil }) { await collector.append($0) }
            let states = await collector.frames.enumerated().filter { $0.offset.isMultiple(of: 10) }.map { index, frame in
                var state = UIState(interval: frame.timestamp..<(frame.timestamp + 0.01), representativeTimestamp: Double(index) / 30, stabilityScore: 1)
                state.original = frame.original
                return state
            }
            let files = try await ScreenshotExporter.export(states: states, from: video, to: folder)
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            for (index, file) in files.enumerated() {
                let expected = try await generator.image(at: CMTime(value: Int64(index * 10), timescale: 30)).image
                let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
                #expect(try rgba(#require(CGImageSourceCreateImageAtIndex(source, 0, nil))) == rgba(expected), "frame \(index * 10)")
                #expect(states[index].original?.take() == nil)
            }
        }
    }

    private func rgba(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes {
            let context = try #require(CGContext(data: $0.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    /// iPhones record full-range luma.
    @Test(.disabled(if: isVirtualMachine, "Requires a physical Mac")) func fullRangeRecordingIsAnalyzedInVideoRange() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("recording.mov")
        try await writeRecording(to: video, frameCount: 150, codec: .hevc, pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        let track = try #require(try await AVURLAsset(url: video).loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let extensions = try #require(CMFormatDescriptionGetExtensions(format) as? [CFString: Any])
        #expect(extensions[kCMFormatDescriptionExtension_FullRangeVideo] as? Bool == true)
        // The decoder's own conversion rounds some levels differently on M1 and M6 chips, and scaling can double that.
        try await expectVideoRangeFrames(video, maximumDifference: 2)
    }

    @Test func cancellationStopsTheReader() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("recording.mov")
        try await writeRecording(to: video, frameCount: 150)
        let operation = Task {
            try await VideoDecoder.decode(url: video, onFrames: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }, onProgress: { _ in })
        }
        await #expect(throws: CancellationError.self) { try await operation.value }
    }

    /// Large images are compressed in bands. Every band boundary must stay invisible to a PNG reader.
    @Test func bandedPNGKeepsEveryPixel() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let width = 1180, height = 2556
        var generator = SystemRandomNumberGenerator()
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                pixels[offset] = UInt8(truncatingIfNeeded: x / 8)
                pixels[offset + 1] = UInt8(truncatingIfNeeded: y / 8)
                pixels[offset + 2] = y % 300 < 40 ? UInt8.random(in: 0...255, using: &generator) : 90
            }
        }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let layout = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        let source = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: space, bitmapInfo: layout, provider: provider, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
        let file = folder.appendingPathComponent("banded.png")
        #expect(ScreenshotExporter.writeFastPNG(source, to: file))
        let decoded = try #require(CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        #expect(decoded.width == width && decoded.height == height)
        var result = [UInt8](repeating: 0, count: pixels.count)
        try result.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space, bitmapInfo: layout.rawValue))
            context.draw(decoded, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        #expect(result == pixels)
    }

    /// Compares the proxies with the ones of frames that the decoder converts to video range.
    private func expectVideoRangeFrames(_ video: URL, maximumDifference: Int) async throws {
        let asset = AVURLAsset(url: video)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        ])
        let provider = reader.outputProvider(for: output)
        try reader.start()
        let generator = FrameProxyGenerator()
        var expected: [Frame] = []
        while let sample = try await provider.next() {
            let time = sample.presentationTimeStamp.seconds
            let frame = sample.withUnsafeSampleBuffer { buffer in
                CMSampleBufferGetImageBuffer(buffer).flatMap {
                    generator.makeFrameFromNV12(pixelBuffer: $0, rotation: 0, timestamp: time)
                }
            }
            if let frame { expected.append(frame) }
        }
        let collector = FrameCollector()
        _ = try await VideoDecoder.decode(url: video, previewRequest: { nil },
            onFrames: { await collector.append($0) }, onProgress: { _ in })
        let frames = await collector.frames
        #expect(expected.count > 100)
        #expect(frames.map(\.timestamp) == expected.map(\.timestamp))
        let difference = zip(frames, expected).map { frame, expected in
            zip(frame.luma, expected.luma).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
        }.max() ?? 0
        #expect(difference <= maximumDifference)
    }

    /// 30 fps with a sync sample every second and reordered frames, like a real recording.
    private func writeRecording(to url: URL, frameCount: Int, codec: AVVideoCodecType = .h264,
                                pixelFormat: OSType = kCVPixelFormatType_32BGRA, transform: CGAffineTransform = .identity) async throws {
        let width = 480, height = 640
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 30, AVVideoAllowFrameReorderingKey: true]
        ])
        input.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(pixelFormat),
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for index in 0..<frameCount {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &buffer)
            let pixelBuffer = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            let isPlanar = CVPixelBufferIsPlanar(pixelBuffer)
            let base = try #require(isPlanar ? CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) : CVPixelBufferGetBaseAddress(pixelBuffer))
            let rowBytes = isPlanar ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0) : CVPixelBufferGetBytesPerRow(pixelBuffer)
            // A bar that moves on every frame makes each frame distinct. The gradient covers most luma values.
            for y in 0..<height { memset(base + y * rowBytes, (y + index * 4) % height < 60 ? 230 : Int32(y * 200 / height), rowBytes) }
            if isPlanar, let chroma = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) {
                let bytes = chroma.assumingMemoryBound(to: UInt8.self), rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
                // Small patches: a chroma row that moves or blurs by one pixel shows.
                for y in 0..<height / 2 { for x in 0..<width { bytes[y * rowBytes + x] = UInt8(60 + (x / 6 * 37 + y / 3 * 53) % 130) } }
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            #expect(adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: Int64(index), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

private actor FrameCollector {
    private(set) var frames: [Frame] = []
    func append(_ frames: [Frame]) { self.frames += frames }
}
