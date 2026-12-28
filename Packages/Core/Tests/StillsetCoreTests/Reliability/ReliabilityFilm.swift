import AVFoundation
import CoreGraphics
import CoreText
import Foundation

/// Draws an app screen in points. It remembers the text that stays visible, so OCR can be checked too.
final class Canvas {
    let context: CGContext
    let size: CGSize
    private(set) var texts: [(text: String, box: CGRect)] = []

    init(size: CGSize, scale: CGFloat, data: UnsafeMutableRawPointer? = nil, rowBytes: Int = 0) {
        self.size = size
        context = CGContext(data: data, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                            bytesPerRow: rowBytes, space: CGColorSpace(name: CGColorSpace.itur_709)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.translateBy(x: 0, y: size.height * scale)
        context.scaleBy(x: scale, y: -scale)
    }

    func fill(_ rect: CGRect, _ color: Int, radius: CGFloat = 0, alpha: CGFloat = 1) {
        if alpha == 1 { texts.removeAll { rect.contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) } }
        context.setFillColor(Self.color(color, alpha))
        context.addPath(CGPath(roundedRect: rect, cornerWidth: min(radius, rect.width / 2), cornerHeight: min(radius, rect.height / 2), transform: nil))
        context.fillPath()
    }

    func stroke(_ rect: CGRect, _ color: Int, radius: CGFloat = 0, width: CGFloat = 1) {
        context.setStrokeColor(Self.color(color, 1))
        context.setLineWidth(width)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.strokePath()
    }

    func line(_ points: [CGPoint], _ color: Int, width: CGFloat = 2) {
        context.setStrokeColor(Self.color(color, 1))
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.addLines(between: points)
        context.strokePath()
    }

    enum Alignment { case leading, center, trailing }

    /// `y` is the vertical center of the line.
    func text(_ string: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 17, _ color: Int = 0x000000,
              bold: Bool = false, _ alignment: Alignment = .leading) {
        let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)!
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: Self.color(color, 1)] as CFDictionary
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, string as CFString, attributes)!)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let left = switch alignment {
        case .leading: x
        case .center: x - width / 2
        case .trailing: x - width
        }
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: left, y: y + size * 0.35)
        CTLineDraw(line, context)
        context.restoreGState()
        texts.append((string, CGRect(x: left, y: y - size / 2, width: width, height: size)))
    }

    func draw(_ image: CGImage, in rect: CGRect) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    func clipped(to rect: CGRect, _ body: () -> Void) {
        context.saveGState()
        context.clip(to: rect)
        body()
        context.restoreGState()
        texts.removeAll { !$0.box.intersects(CGRect(origin: .zero, size: size)) }
    }

    private static func color(_ hex: Int, _ alpha: CGFloat) -> CGColor {
        CGColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
}

/// A recording whose expected captures are known, because every screen in it was drawn on purpose.
final class ReliabilityFilm {
    typealias Draw = (Canvas) -> Void
    typealias Animation = (Canvas, _ time: Double) -> Void

    struct Moment {
        /// Two moments with the same state look the same, and two with the same screen are the same page.
        let state: String
        let screen: String
        /// Words of which the name must contain one.
        let names: [String]
        let range: Range<Double>
        /// False for moments that may be captured or not, such as an unfinished word.
        let isRequired: Bool
        let texts: [String]
    }

    private struct Step {
        let duration: Double
        let isAnimated: Bool
        let draw: Animation
    }

    let name: String
    let size: CGSize
    let scale: CGFloat
    private(set) var moments: [Moment] = []
    private var steps: [Step] = []
    private(set) var duration = 0.0

    init(_ name: String, size: CGSize = CGSize(width: 393, height: 852), scale: CGFloat = 3) {
        self.name = name
        self.size = size
        self.scale = scale
    }

    /// Shows a screen. `animation` runs over it without making a new state.
    func hold(_ state: String, screen: String, names: [String], _ seconds: Double, required: Bool = true,
              animation: Animation? = nil, _ draw: @escaping Draw) {
        let still = Canvas(size: size, scale: 1)
        draw(still)
        moments.append(Moment(state: state, screen: screen, names: names, range: duration..<(duration + seconds),
                              isRequired: required, texts: still.texts.map(\.text)))
        add(seconds, animated: animation != nil) { canvas, time in
            draw(canvas)
            animation?(canvas, time)
        }
    }

    /// Something that moves and must not be captured by itself.
    func move(_ seconds: Double, _ draw: @escaping (Canvas, _ progress: Double) -> Void) {
        let start = duration
        add(seconds, animated: true) { canvas, time in
            let linear = min(1, max(0, (time - start) / seconds))
            draw(canvas, 1 - pow(1 - linear, 3))
        }
    }

    func push(from: @escaping Draw, to: @escaping Draw, back: Bool = false, _ seconds: Double = 0.35) {
        let (first, second) = (image(from), image(to)), size = size
        move(seconds) { canvas, progress in
            let slide = back ? 1 - progress : progress
            let (under, over) = back ? (second, first) : (first, second)
            canvas.draw(under, in: CGRect(origin: CGPoint(x: -slide * size.width * 0.3, y: 0), size: size))
            canvas.draw(over, in: CGRect(origin: CGPoint(x: (1 - slide) * size.width, y: 0), size: size))
        }
    }

    func fade(from: @escaping Draw, to: @escaping Draw, _ seconds: Double = 0.25) {
        let (first, second) = (image(from), image(to)), bounds = CGRect(origin: .zero, size: size)
        move(seconds) { canvas, progress in
            canvas.draw(first, in: bounds)
            canvas.context.setAlpha(progress)
            canvas.draw(second, in: bounds)
            canvas.context.setAlpha(1)
        }
    }

    private func add(_ seconds: Double, animated: Bool, _ draw: @escaping Animation) {
        steps.append(Step(duration: seconds, isAnimated: animated, draw: draw))
        duration += seconds
    }

    private func image(_ draw: Draw) -> CGImage {
        let canvas = Canvas(size: size, scale: scale)
        draw(canvas)
        return canvas.context.makeImage()!
    }

    func write(to url: URL) async throws {
        let width = Int(size.width * scale) / 2 * 2, height = Int(size.height * scale) / 2 * 2
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        var index = 0, end = 0.0
        for step in steps {
            end += step.duration
            var buffer: CVPixelBuffer?
            while Double(index) / 60 < end - 0.0001 {
                if buffer == nil || step.isAnimated {
                    // The writer accepts frames faster than it encodes them, and would fill the memory.
                    buffer = nil
                    let limit = [kCVPixelBufferPoolAllocationThresholdKey: 12] as CFDictionary
                    var status = kCVReturnWouldExceedAllocationThreshold
                    while status == kCVReturnWouldExceedAllocationThreshold {
                        status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, adaptor.pixelBufferPool!, limit, &buffer)
                        guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                        if status == kCVReturnWouldExceedAllocationThreshold { try await Task.sleep(for: .milliseconds(2)) }
                    }
                    guard status == kCVReturnSuccess else { throw CocoaError(.fileWriteUnknown) }
                    CVPixelBufferLockBaseAddress(buffer!, [])
                    let canvas = Canvas(size: CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale), scale: scale,
                                        data: CVPixelBufferGetBaseAddress(buffer!), rowBytes: CVPixelBufferGetBytesPerRow(buffer!))
                    step.draw(canvas, Double(index) / 60)
                    CVPixelBufferUnlockBaseAddress(buffer!, [])
                }
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                    try await Task.sleep(for: .milliseconds(2))
                }
                adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 60))
                index += 1
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}
