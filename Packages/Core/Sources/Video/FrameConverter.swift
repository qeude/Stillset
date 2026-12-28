import CoreGraphics
import CoreMedia
import Foundation
import Synchronization
import VideoToolbox

/// Turns the pixels the analysis already decoded into the image an export of the same frame gives.
///
/// Media engines differ between chips, and recordings differ in their colors. So the first frame of each format is
/// exported the usual way and compared: its conversion must match to the bit before the next frames rely on it.
struct FrameConverter: Sendable {
    private struct Verdict: @unchecked Sendable {
        let format: CMFormatDescription
        let isExact: Bool
    }
    private static let verdicts = Mutex<[Verdict]>([])

    // Format descriptions are immutable.
    nonisolated(unsafe) private let format: CMFormatDescription

    init(format: CMFormatDescription) { self.format = format }

    /// Nil until `verify` has seen a frame of this format.
    var isExact: Bool? {
        Self.verdicts.withLock { $0.first { CMFormatDescriptionEqual($0.format, otherFormatDescription: format) }?.isExact }
    }

    func verify(_ pixels: CVPixelBuffer, against exact: CGImage) {
        guard isExact == nil, let expected = Self.rgb(exact) else { return }
        // A plain frame, such as a black one, looks the same after a wrong conversion.
        guard expected.dropFirst(4) != expected.dropLast(4) else { return }
        let converted = image(from: pixels)
        let isExact = converted?.colorSpace == exact.colorSpace && converted.flatMap(Self.rgb) == expected
        let verdict = Verdict(format: format, isExact: isExact)
        Self.verdicts.withLock { $0.append(verdict) }
    }

    func image(from pixels: CVPixelBuffer) -> CGImage? {
        var session: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
        var converted: CVPixelBuffer?
        CVPixelBufferCreate(nil, CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels), kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &converted)
        guard let session, let converted else { return nil }
        defer { VTPixelTransferSessionInvalidate(session) }
        guard VTPixelTransferSessionTransferImage(session, from: pixels, to: converted) == noErr else { return nil }
        CVBufferPropagateAttachments(pixels, converted)
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(converted, options: nil, imageOut: &image)
        return image
    }

    private static func rgb(_ image: CGImage) -> Data? {
        let rowBytes = image.width * 4
        var bytes = Data(count: rowBytes * image.height)
        let isDrawn = bytes.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: rowBytes, space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        return isDrawn ? bytes : nil
    }
}
