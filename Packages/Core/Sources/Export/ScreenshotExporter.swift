import AVFoundation
import CoreVideo
import Darwin
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers
import zlib

public enum ScreenshotExporter {
    /// Keep the streamed files valid for existing drags and clipboard references.
    public static func prepareNamedFiles(
        files: [URL], screenNames: [String], work: ProcessingLane = .standalone()
    ) async throws -> [URL] {
        guard files.count == screenNames.count else { throw ScreenshotExportError.invalidNameCount }
        let width = max(3, String(files.count).count)
        var named: [URL] = []
        for (index, file) in files.enumerated() {
            let title = screenNames[index]
            let destination = try await work.perform {
                let name = numberedName(index: index, width: width, screenName: title)
                if file.lastPathComponent == name + ".png", FileManager.default.fileExists(atPath: file.path) { return file }
                let destination = nonconflictingURL(folder: file.deletingLastPathComponent(), name: name)
                do { try FileManager.default.linkItem(at: file, to: destination) }
                catch { try FileManager.default.copyItem(at: file, to: destination) }
                return destination
            }
            named.append(destination)
        }
        return named
    }

    @discardableResult
    public static func copy(
        plan: ScreenshotExportPlan,
        to folderURL: URL,
        work: ProcessingLane = .standalone(),
        onProgress: @Sendable (Double, String) async throws -> Void = { _, _ in }
    ) async throws -> [URL] {
        let count = plan.fileCount
        var copied: [URL] = []
        copied.reserveCapacity(count)
        switch plan {
        case .singleFolder(let entries):
            let width = max(3, String(count).count)
            for (index, entry) in entries.enumerated() {
                let name = numberedName(index: index, width: width, screenName: entry.screenName)
                let file = try await work.perform { try copySource(entry.sourceURL, to: folderURL, name: name) }
                copied.append(file)
                try await onProgress(Double(copied.count) / Double(count), String(localized: "Screenshot \(copied.count) of \(count)", bundle: .module))
            }
        case .screenFolders(let allGroups):
            let groups = allGroups.filter { !$0.sourceURLs.isEmpty }
            let groupWidth = max(3, String(groups.count).count)
            for (index, group) in groups.enumerated() {
                let folder = try await work.perform {
                    try createExportFolder(in: folderURL,
                        name: numberedName(index: index, width: groupWidth, screenName: group.screenName))
                }
                let fileWidth = max(3, String(group.sourceURLs.count).count)
                for (fileIndex, source) in group.sourceURLs.enumerated() {
                    let name = numberedName(index: fileIndex, width: fileWidth, screenName: group.screenName)
                    let file = try await work.perform { try copySource(source, to: folder, name: name) }
                    copied.append(file)
                    try await onProgress(Double(copied.count) / Double(count), String(localized: "Screenshot \(copied.count) of \(count)", bundle: .module))
                }
            }
        }
        try Task.checkCancellation()
        return copied
    }

    private static func copySource(_ source: URL, to folder: URL, name: String) throws -> URL {
        var suffix = 1
        while true {
            try Task.checkCancellation()
            let component = suffix == 1 ? name : "\(name)-\(suffix)"
            let destination = folder.appendingPathComponent("\(component).png")
            do {
                try FileManager.default.copyItem(at: source, to: destination)
                return destination
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                suffix += 1
            }
        }
    }

    @discardableResult
    public static func copy(
        files: [URL], to folderURL: URL, work: ProcessingLane = .standalone(),
        onProgress: @Sendable (Double, String) async throws -> Void = { _, _ in }
    ) async throws -> [URL] {
        var copied: [URL] = []
        for (index, file) in files.enumerated() {
            let destination = try await work.perform {
                let destination = nonconflictingURL(folder: folderURL, name: file.deletingPathExtension().lastPathComponent)
                try FileManager.default.copyItem(at: file, to: destination)
                return destination
            }
            copied.append(destination)
            try await onProgress(Double(index + 1) / Double(files.count), String(localized: "Screenshot \(index + 1) of \(files.count)", bundle: .module))
        }
        try Task.checkCancellation()
        return copied
    }

    @discardableResult
    public static func export(
        states: [UIState], from videoURL: URL, to folderURL: URL,
        startingIndex: Int = 0,
        work: ProcessingLane = .standalone(),
        onProgress: @escaping @Sendable (Double, String) async throws -> Void = { _, _ in },
        onScreenshot: @escaping @Sendable (Int, URL) async throws -> Void = { _, _ in }
    ) async throws -> [URL] {
        try await exportOriginals(states: states, from: videoURL, to: folderURL,
                                  startingIndex: startingIndex, work: work,
                                  onProgress: onProgress, onScreenshot: onScreenshot, encode: writePNG)
    }

    static func exportOriginals(
        states: [UIState], from videoURL: URL, to folderURL: URL, startingIndex: Int = 0,
        work: ProcessingLane? = nil,
        onProgress: @escaping @Sendable (Double, String) async throws -> Void = { _, _ in },
        onScreenshot: @escaping @Sendable (Int, URL) async throws -> Void = { _, _ in },
        encode: @escaping @Sendable (CGImage, URL) async throws -> Void
    ) async throws -> [URL] {
        let asset = AVURLAsset(url: videoURL)
        let generator = Mutex(AVAssetImageGenerator(asset: asset))
        generator.withLock {
            $0.appliesPreferredTrackTransform = true
            $0.requestedTimeToleranceBefore = .zero
            $0.requestedTimeToleranceAfter = .zero
        }
        defer { generator.withLock { $0.cancelAllCGImageGeneration() } }
        return try await withTaskCancellationHandler {
            var outputURLs: [URL] = []
            outputURLs.reserveCapacity(states.count)
            let track = try await asset.loadTracks(withMediaType: .video).first
            let timescale = try await track?.load(.naturalTimeScale) ?? 600
            let extractor: FrameExtractor? = if let track { try await FrameExtractor(asset: asset, track: track) } else { nil }
            let converter: FrameConverter? = if let track { try await FrameExtractor.plainFormat(of: track).map(FrameConverter.init) } else { nil }
            let times = states.map { extractionTime(for: $0.representativeTimestamp, timescale: timescale) }
            for start in stride(from: 0, to: states.count, by: 4) {
                try Task.checkCancellation()
                let indices = Array(start..<min(start + 4, states.count))
                let (events, continuation) = AsyncStream.makeStream(of: ExportEvent.self)
                let decode: @Sendable () async throws -> Void = {
                    var remaining = indices
                    // The analysis already decoded most frames. Taking the pixels releases them after this batch.
                    var unverified: (index: Int, pixels: CVPixelBuffer)?
                    for index in indices {
                        guard let pixels = states[index].original?.take(), let converter else { continue }
                        switch converter.isExact {
                        case true?:
                            guard let image = converter.image(from: pixels) else { continue }
                            continuation.yield(.decoded(index, image))
                            remaining.removeAll { $0 == index }
                        case false?: continue
                        case nil: unverified = unverified ?? (index, pixels)
                        }
                    }
                    func publish(_ index: Int, _ image: CGImage) {
                        continuation.yield(.decoded(index, image))
                        remaining.removeAll { $0 == index }
                        if let frame = unverified, frame.index == index { converter?.verify(frame.pixels, against: image) }
                    }
                    if let extractor, !remaining.isEmpty {
                        try await withThrowingTaskGroup(of: (Int, CGImage?).self) { group in
                            for index in remaining {
                                group.addTask { (index, try await extractor.image(at: times[index])) }
                            }
                            for try await case let (index, image?) in group { publish(index, image) }
                        }
                    }
                    guard !remaining.isEmpty else { return }
                    let images = generator.withLock { $0.images(for: remaining.map { times[$0] }) }
                    for await result in images {
                        try Task.checkCancellation()
                        let image = try result.image
                        guard let index = remaining.first(where: { CMTimeCompare(times[$0], result.requestedTime) == 0 }) else {
                            throw ScreenshotExportError.invalidImageSequence
                        }
                        publish(index, image)
                    }
                    try Task.checkCancellation()
                    guard remaining.isEmpty else { throw ScreenshotExportError.invalidImageSequence }
                }
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask {
                        do {
                            if let work { try await work.perform(decode) } else { try await decode() }
                        } catch { continuation.yield(.failed(error)) }
                    }
                    // Encoders run while the generator still decodes the rest of the batch.
                    var ready: [Int: URL] = [:]
                    var next = start
                    for await event in events {
                        try Task.checkCancellation()
                        switch event {
                        case .failed(let error): throw error
                        case let .decoded(index, image):
                            let baseName = String(format: "%03d_%@", startingIndex + index + 1,
                                                  timestampName(states[index].representativeTimestamp))
                            let destinationURL = nonconflictingURL(folder: folderURL, name: baseName)
                            group.addTask {
                                do {
                                    try await encode(image, destinationURL)
                                    continuation.yield(.encoded(index, destinationURL))
                                } catch { continuation.yield(.failed(error)) }
                            }
                        case let .encoded(index, url): ready[index] = url
                        }
                        while let url = ready.removeValue(forKey: next) {
                            try Task.checkCancellation()
                            outputURLs.append(url)
                            try await onScreenshot(next, url)
                            try await onProgress(Double(next + 1) / Double(states.count), String(localized: "Screenshot \(next + 1) of \(states.count)", bundle: .module))
                            try Task.checkCancellation()
                            next += 1
                        }
                        if next == start + indices.count { break }
                    }
                    // Cancellation ends the event stream early.
                    try Task.checkCancellation()
                    try await group.waitForAll()
                }
            }
            try Task.checkCancellation()
            return outputURLs
        } onCancel: { generator.withLock { $0.cancelAllCGImageGeneration() } }
    }

    /// Restores the frame's exact time. Rounding below it returns the previous frame, and a time inside the frame
    /// makes AVAssetImageGenerator fail with "Cannot Decode" when a batch requests that frame twice.
    static func extractionTime(for timestamp: TimeInterval, timescale: CMTimeScale) -> CMTime {
        CMTime(value: CMTimeValue((timestamp * Double(timescale)).rounded()), timescale: timescale)
    }

    static func writePNG(_ image: CGImage, to url: URL) async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                if writeFastPNG(image, to: url) {
                    continuation.resume()
                    return
                }
                guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                    continuation.resume(throwing: ScreenshotExportError.cannotCreateFile(url))
                    return
                }
                CGImageDestinationAddImage(destination, image, nil)
                guard CGImageDestinationFinalize(destination) else {
                    continuation.resume(throwing: ScreenshotExportError.cannotWriteFile(url))
                    return
                }
                continuation.resume()
            }
        }
        try Task.checkCancellation()
    }

    /// Writes a standard lossless 8-bit RGB PNG using zlib level 1 (Z_BEST_SPEED) and no row filtering.
    static func writeFastPNG(_ image: CGImage, to url: URL) -> Bool {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return false }

        // Render into tightly packed 8-bit RGBA preserving the source RGB color space (or device RGB if unspecified).
        let rgbaRowBytes = width * 4
        var rgba = [UInt8](repeating: 0, count: rgbaRowBytes * height)
        let sourceSpace = image.colorSpace
        let targetSpace: CGColorSpace
        if let sourceSpace {
            guard sourceSpace.model == .rgb else { return false }
            targetSpace = sourceSpace
        } else {
            targetSpace = CGColorSpaceCreateDeviceRGB()
        }

        // Preserve original color profile via iCCP (or sRGB); fall back to ImageIO if a tagged RGB space has no ICC data.
        var iccpPayload: [UInt8]?
        var writeSRGBChunk = false
        if let sourceSpace {
            if let iccData = sourceSpace.copyICCData() as Data?, !iccData.isEmpty {
                var iccBound = Int(compressBound(uLong(iccData.count)))
                var compressedICC = [UInt8](repeating: 0, count: iccBound)
                var iccDestLen = uLongf(iccBound)
                let iccStatus = iccData.withUnsafeBytes { src in
                    compressedICC.withUnsafeMutableBufferPointer { dst in
                        compress2(dst.baseAddress, &iccDestLen,
                                  src.baseAddress?.assumingMemoryBound(to: Bytef.self),
                                  uLong(iccData.count), Z_BEST_SPEED)
                    }
                }
                guard iccStatus == Z_OK else { return false }
                iccBound = Int(iccDestLen)
                // PNG iCCP format: profile name ("ICC Profile") + NUL + compression method (0 = zlib) + compressed bytes.
                var payload: [UInt8] = [0x49, 0x43, 0x43, 0x20, 0x50, 0x72, 0x6F, 0x66, 0x69, 0x6C, 0x65, 0x00, 0x00]
                payload.reserveCapacity(payload.count + iccBound)
                payload.append(contentsOf: compressedICC.prefix(iccBound))
                iccpPayload = payload
            } else if sourceSpace.name == CGColorSpace.sRGB {
                writeSRGBChunk = true
            } else {
                return false
            }
        }

        let rendered = rgba.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: rgbaRowBytes,
                space: targetSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return false }

        guard let compressed = rgba.withUnsafeBufferPointer({ compressedScanlines(rgba: $0, width: width, height: height) }) else {
            return false
        }

        var out = Data()
        out.reserveCapacity(64 + compressed.count)
        out.append(contentsOf: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        func appendChunk(_ type: [UInt8], _ payload: UnsafeRawBufferPointer) {
            var length = UInt32(payload.count).bigEndian
            withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
            out.append(contentsOf: type)
            if payload.count > 0, let base = payload.baseAddress {
                out.append(base.assumingMemoryBound(to: UInt8.self), count: payload.count)
            }
            var crc = crc32(0, nil, 0)
            crc = type.withUnsafeBufferPointer { crc32(crc, $0.baseAddress, uInt($0.count)) }
            if payload.count > 0, let base = payload.baseAddress {
                crc = crc32(crc, base.assumingMemoryBound(to: Bytef.self), uInt(payload.count))
            }
            var crcBE = UInt32(crc).bigEndian
            withUnsafeBytes(of: &crcBE) { out.append(contentsOf: $0) }
        }

        // IHDR: width, height, bitDepth=8, colorType=2 (RGB), compression=0, filter=0, interlace=0
        var ihdr = [UInt8](repeating: 0, count: 13)
        let wBE = UInt32(width).bigEndian
        let hBE = UInt32(height).bigEndian
        withUnsafeBytes(of: wBE) { ihdr.replaceSubrange(0..<4, with: $0) }
        withUnsafeBytes(of: hBE) { ihdr.replaceSubrange(4..<8, with: $0) }
        ihdr[8] = 8
        ihdr[9] = 2
        ihdr.withUnsafeBytes { appendChunk([0x49, 0x48, 0x44, 0x52], $0) }

        // Color profile chunk (iCCP or sRGB) immediately after IHDR.
        if let iccpPayload {
            iccpPayload.withUnsafeBytes { appendChunk([0x69, 0x43, 0x43, 0x50], $0) }
        } else if writeSRGBChunk {
            let srgb: [UInt8] = [0x00] // Perceptual rendering intent
            srgb.withUnsafeBytes { appendChunk([0x73, 0x52, 0x47, 0x42], $0) }
        }

        // IDAT
        compressed.withUnsafeBytes { buf in
            appendChunk([0x49, 0x44, 0x41, 0x54], buf)
        }

        // IEND
        appendChunk([0x49, 0x45, 0x4E, 0x44], UnsafeRawBufferPointer(start: nil, count: 0))

        do {
            try out.write(to: url, options: [])
            return true
        } catch {
            return false
        }
    }

    /// Packs RGBA rows into PNG scanlines and compresses horizontal bands on several cores.
    /// Every band but the last ends on a byte boundary (Z_SYNC_FLUSH), so together they form one ordinary zlib stream.
    /// The band count depends only on the image, which keeps the file bytes the same on every Mac.
    private static func compressedScanlines(rgba: UnsafeBufferPointer<UInt8>, width: Int, height: Int) -> [UInt8]? {
        // Filter byte (0 = None) + 3 RGB bytes per pixel: 25% smaller than RGBA for opaque video frames.
        let scanlineWidth = 1 + width * 3
        let bandCount = max(1, min(8, height, scanlineWidth * height / (1 << 20)))
        let bands = Mutex([(bytes: [UInt8], adler: uLong, rawCount: Int)?](repeating: nil, count: bandCount))
        nonisolated(unsafe) let source = rgba
        DispatchQueue.concurrentPerform(iterations: bandCount) { band in
            let rows = (band * height / bandCount)..<((band + 1) * height / bandCount)
            let raw = [UInt8](unsafeUninitializedCapacity: scanlineWidth * rows.count) { destination, count in
                var output = 0
                for y in rows {
                    destination[output] = 0
                    output += 1
                    var input = y * width * 4
                    for _ in 0..<width {
                        destination[output] = source[input]
                        destination[output + 1] = source[input + 1]
                        destination[output + 2] = source[input + 2]
                        input += 4
                        output += 3
                    }
                }
                count = output
            }
            guard let bytes = deflated(raw, isLast: band == bandCount - 1) else { return }
            let adler = adler32(1, raw, uInt(raw.count))
            bands.withLock { $0[band] = (bytes, adler, raw.count) }
        }
        let completed = bands.withLock { $0 }.compactMap { $0 }
        guard completed.count == bandCount else { return nil }
        var stream: [UInt8] = [0x78, 0x01]
        stream.reserveCapacity(6 + completed.reduce(0) { $0 + $1.bytes.count })
        var adler: uLong = 1
        for band in completed {
            stream.append(contentsOf: band.bytes)
            adler = adler32_combine(adler, band.adler, band.rawCount)
        }
        withUnsafeBytes(of: UInt32(adler).bigEndian) { stream.append(contentsOf: $0) }
        return stream
    }

    /// Raw deflate, without the zlib header and checksum.
    private static func deflated(_ raw: [UInt8], isLast: Bool) -> [UInt8]? {
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_BEST_SPEED, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { deflateEnd(&stream) }
        // A sync flush adds an empty stored block after the bounded output.
        let capacity = Int(deflateBound(&stream, uLong(raw.count))) + 16
        var succeeded = false
        let bytes = [UInt8](unsafeUninitializedCapacity: capacity) { destination, count in
            raw.withUnsafeBufferPointer { source in
                stream.next_in = UnsafeMutablePointer(mutating: source.baseAddress)
                stream.avail_in = uInt(source.count)
                stream.next_out = destination.baseAddress
                stream.avail_out = uInt(capacity)
                let status = deflate(&stream, isLast ? Z_FINISH : Z_SYNC_FLUSH)
                succeeded = status == (isLast ? Z_STREAM_END : Z_OK) && stream.avail_in == 0 && stream.avail_out > 0
            }
            count = capacity - Int(stream.avail_out)
        }
        return succeeded ? bytes : nil
    }

    private static func timestampName(_ timestamp: TimeInterval) -> String {
        let wholeMilliseconds = max(0, Int((timestamp * 1000).rounded()))
        let minutes = wholeMilliseconds / 60_000
        let seconds = (wholeMilliseconds / 1000) % 60
        let milliseconds = wholeMilliseconds % 1000
        return String(format: "%02d-%02d.%03d", minutes, seconds, milliseconds)
    }

    private static func numberedName(index: Int, width: Int, screenName: String) -> String {
        let title = screenName.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let slug = title.split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
        return String(format: "%0*d", width, index + 1) + "_" + (slug.isEmpty ? "ecran" : String(slug.prefix(64)))
    }

    private static func createExportFolder(in parent: URL, name: String) throws -> URL {
        var suffix = 1
        while true {
            try Task.checkCancellation()
            let component = suffix == 1 ? name : "\(name)-\(suffix)"
            let folder = parent.appendingPathComponent(component, isDirectory: true)
            if folder.path.withCString({ mkdir($0, 0o777) }) == 0 { return folder }
            let code = errno
            guard code == EEXIST else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: folder.path])
            }
            suffix += 1
        }
    }

    private static func nonconflictingURL(folder: URL, name: String) -> URL {
        let first = folder.appendingPathComponent("\(name).png")
        guard FileManager.default.fileExists(atPath: first.path) else { return first }
        var suffix = 2
        while true {
            let candidate = folder.appendingPathComponent("\(name)-\(suffix).png")
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            suffix += 1
        }
    }
}

private enum ExportEvent: Sendable {
    case decoded(Int, CGImage)
    case encoded(Int, URL)
    case failed(Error)
}

public enum ScreenshotExportError: LocalizedError {
    case invalidImageSequence
    case invalidNameCount
    case cannotCreateFile(URL)
    case cannotWriteFile(URL)

    public var errorDescription: String? {
        switch self {
        case .invalidImageSequence: String(localized: "The video did not provide every requested screenshot.", bundle: .module)
        case .invalidNameCount: String(localized: "Every screenshot must have a screen name.", bundle: .module)
        case .cannotCreateFile(let url): String(localized: "Could not create \(url.lastPathComponent).", bundle: .module)
        case .cannotWriteFile(let url): String(localized: "Could not write \(url.lastPathComponent).", bundle: .module)
        }
    }
}
