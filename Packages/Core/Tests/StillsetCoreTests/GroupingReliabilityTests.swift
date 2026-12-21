import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Synchronization
@testable import StillsetCore
import Testing
import UniformTypeIdentifiers

struct GroupingReliabilityTests {
    @Test func canonicalGroupKeyMergesCaseDiacriticAndPunctuationVariants() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try (0..<4).map { index -> URL in
            let url = folder.appendingPathComponent("screen-\(index).png")
            let ctx = try #require(CGContext(data: nil, width: 120, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            ctx.setFillColor(CGColor(gray: CGFloat(index) * 0.25, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 240))
            let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
            try #require(CGImageDestinationFinalize(dest))
            return url
        }
        let titles = ["Réglages", "Reglages", "Réglages !", "Paramètres"]
        let analyzer = ScreenCatalogAnalyzer(recognizeImage: { data, _ in
            let idx = try #require(files.firstIndex { (try? Data(contentsOf: $0)) == data })
            return ScreenVisionFallback.Recognition(
                title: titles[idx], pickerName: nil, lines: [], titleConfidence: 1
            )
        })
        let catalog = try await analyzer.analyze(fileURLs: files, useFoundationModels: false)
        #expect(catalog.classifications.count == 4)
        // First three variants share one screenID and the canonical first-seen name (preserving RecentAnalysisCache invariant).
        #expect(catalog.classifications[0].screenID == catalog.classifications[1].screenID)
        #expect(catalog.classifications[0].screenID == catalog.classifications[2].screenID)
        #expect(catalog.classifications[0].name == "Réglages")
        #expect(catalog.classifications[1].name == "Réglages")
        #expect(catalog.classifications[2].name == "Réglages")
        #expect(catalog.classifications[3].screenID != catalog.classifications[0].screenID)
        #expect(catalog.classifications[3].name == "Paramètres")
    }

    @Test func deepScrolledContinuationWithConsistentShiftSharesOriginalScreenGroup() async throws {
        // 8 lines in first screen, 8 lines in second screen, 3 shared (37.5% overlap) all shifted up by +0.25.
        let firstLines = [
            "Notifications", "Confidentialité", "Stockage local", "Langue de l'app",
            "Apparence", "Accessibilité", "Téléchargements", "Lecture audio"
        ].enumerated().map { offset, text in
            ScreenVisionFallback.TextLine(
                text: text,
                box: CGRect(x: 0.1, y: 0.85 - Double(offset) * 0.08, width: 0.5, height: 0.03),
                confidence: 0.75
            )
        }
        let secondLines = [
            "Accessibilité", "Téléchargements", "Lecture audio", "Synchronisation",
            "Licences", "Mentions légales", "Conditions", "À propos"
        ].enumerated().map { offset, text in
            ScreenVisionFallback.TextLine(
                text: text,
                box: CGRect(x: 0.1, y: 0.70 - Double(offset) * 0.08, width: 0.5, height: 0.03),
                confidence: 0.75
            )
        }
        let first = ScreenVisionFallback.Recognition(title: "Réglages", pickerName: nil, lines: firstLines, titleConfidence: 1, hasSheetOverlay: false)
        let second = ScreenVisionFallback.Recognition(title: "Accessibilité", pickerName: nil, lines: secondLines, titleConfidence: 1, hasSheetOverlay: false)
        #expect(second.isScrolledContinuation(of: first))

        // A sheet overlay must never be treated as a scrolled continuation of the dimmed background page.
        let sheet = ScreenVisionFallback.Recognition(title: "Accessibilité", pickerName: nil, lines: secondLines, titleConfidence: 1, hasSheetOverlay: true)
        #expect(!sheet.isScrolledContinuation(of: first))
    }

    @Test func sameTitleNonFormReusesEarlierNameWithoutCallingModel() async throws {
        // Leading-letter title ("Q Rechercher") has fastName == nil, so normally it goes to the model.
        // The first occurrence is supplied via cachedNames; the second has the same reliable title and is not a form,
        // so it must reuse the earlier name without reading the missing image or invoking the model.
        let missing = URL(fileURLWithPath: "/stillset-missing-nonform.png")
        let first = ScreenVisionFallback.Recognition(
            title: "Q Rechercher", pickerName: nil,
            lines: [.init(text: "Résultats A", box: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.03), confidence: 1)],
            titleConfidence: 0.9
        )
        let second = ScreenVisionFallback.Recognition(
            title: "Q Rechercher", pickerName: nil,
            lines: [.init(text: "Résultats B", box: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.03), confidence: 1)],
            titleConfidence: 0.9
        )
        let names = try await ScreenSemanticNamer.classify(
            fileURLs: [missing, missing],
            sources: [0, 1],
            cachedNames: [0: ScreenNameResult(name: "Rechercher", error: nil)],
            recognition: [0: first, 1: second],
            useFoundationModels: true,
            onProgress: { _, _ in }
        )
        #expect(names.count == 2)
        #expect(names[0].name == "Rechercher")
        #expect(names[1].name == "Rechercher")
        #expect(names[1].error == nil)
    }

    @Test func stickyHeaderWithMicroScrolledContentMatchesLocally() throws {
        func writeSticky(scrollOffset: Int) throws -> URL {
            let width = 400, height = 800
            var pixels = [UInt8](repeating: 240, count: width * height)
            // Fixed sticky header in top 6%..15% (y: 48..120) — never moves.
            for y in 60..<100 {
                for x in 40..<240 { pixels[y * width + x] = 20 }
            }
            // Scrollable banded content below y = 120.
            for y in 120..<height {
                let source = y + scrollOffset
                for x in 0..<width { pixels[y * width + x] = (source / 12 + x / 20) % 2 == 0 ? 40 : 200 }
            }
            let provider = CGDataProvider(data: Data(pixels) as CFData)!
            let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider, decode: nil,
                                shouldInterpolate: false, intent: .defaultIntent)!
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
            let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
            return url
        }
        let base = try writeSticky(scrollOffset: 0)
        let scrolled = try writeSticky(scrollOffset: 4)
        defer { try? FileManager.default.removeItem(at: base); try? FileManager.default.removeItem(at: scrolled) }
        #expect(try ScreenCatalogAnalyzer.sameAfterMicroScroll(base, scrolled))
    }

    @Test func droppingLeadingIconHandlesAttachedChevrons() {
        #expect(ScreenVisionFallback.droppingLeadingIcon("<Réglages") == "Réglages")
        #expect(ScreenVisionFallback.droppingLeadingIcon("‹Paramètres") == "Paramètres")
        #expect(ScreenVisionFallback.droppingLeadingIcon("Accueil") == "Accueil")
    }

    @Test func textBatchEligibilityExcludesFormsSheetsAndSparseScreens() {
        let regularLines = ["Rechercher", "SwiftUI", "Vision", "Metal"].enumerated().map { offset, text in
            ScreenVisionFallback.TextLine(text: text, box: CGRect(x: 0.04, y: 0.85 - Double(offset) * 0.14, width: 0.5, height: 0.03), confidence: 1)
        }
        let regular = ScreenVisionFallback.Recognition(title: "Q Rechercher", pickerName: nil, lines: regularLines, titleConfidence: 1, hasSheetOverlay: false)
        #expect(ScreenSemanticNamer.isTextBatchEligible(regular))

        let sheet = ScreenVisionFallback.Recognition(title: "Kilométrage", pickerName: nil, lines: regularLines, titleConfidence: 1, hasSheetOverlay: true)
        #expect(!ScreenSemanticNamer.isTextBatchEligible(sheet))

        let sparse = ScreenVisionFallback.Recognition(title: nil, pickerName: nil, lines: Array(regularLines.prefix(2)), titleConfidence: 0)
        #expect(!ScreenSemanticNamer.isTextBatchEligible(sparse))

        let formLines = ["Marque", "Modèle", "Kilométrage"].enumerated().map { index, text in
            ScreenVisionFallback.TextLine(text: text, box: CGRect(x: 0.08, y: 0.6 - Double(index) * 0.08, width: 0.3, height: 0.02), confidence: 1)
        }
        let form = ScreenVisionFallback.Recognition(title: "Simulation", pickerName: nil, lines: formLines, titleConfidence: 1)
        #expect(!ScreenSemanticNamer.isTextBatchEligible(form))
        #expect(!ScreenSemanticNamer.isTextBatchEligible(nil))
    }

    @Test func slowContinuousDragDoesNotEmitMidTransitionCaptures() {
        var detector = StableStateDetector()
        let width = 120, height = 180
        func makeFrame(time: Double, brightness: UInt8) -> Frame {
            Frame(timestamp: time, width: width, height: height, luma: Data(repeating: brightness, count: width * height))
        }
        var emitted: [StateCandidate] = []
        // 1. Real static pause at brightness 30 (0.0s .. 0.30s)
        for i in 0..<18 {
            if let c = detector.consume(makeFrame(time: Double(i) * (1.0 / 60.0), brightness: 30)) { emitted.append(c) }
        }
        // 2. Slow continuous drag/transition: +2 luma per 60fps frame (below per-frame motion threshold of 0.012*255 = 3.06!)
        // Without anchor drift detection, this 0.5s slow drag would be misclassified as a stable screen!
        for i in 0..<30 {
            let t = 0.30 + Double(i) * (1.0 / 60.0)
            let b = UInt8(min(255, 30 + (i + 1) * 2))
            if let c = detector.consume(makeFrame(time: t, brightness: b)) { emitted.append(c) }
        }
        // 3. Second real static pause at brightness 150 (0.80s .. 1.10s)
        for i in 0..<18 {
            if let c = detector.consume(makeFrame(time: 0.80 + Double(i) * (1.0 / 60.0), brightness: 150)) { emitted.append(c) }
        }
        if let final = detector.finish() { emitted.append(final) }
        // Only the 2 real static screens should be emitted — zero mid-drag transition captures!
        #expect(emitted.count == 2)
    }

    @Test func slowUniformRampDoesNotEmitRepeatedCaptures() {
        var detector = StableStateDetector()
        let width = 120, height = 180
        func makeFrame(time: Double, brightness: UInt8) -> Frame {
            Frame(timestamp: time, width: width, height: height, luma: Data(repeating: brightness, count: width * height))
        }
        var emitted: [StateCandidate] = []
        // 2 seconds of a slow 0.35 luma/frame ramp at 60fps (120 frames).
        for i in 0..<120 {
            let t = Double(i) * (1.0 / 60.0)
            let b = UInt8(min(255, Int((Double(i) * 0.35).rounded())))
            if let c = detector.consume(makeFrame(time: t, brightness: b)) { emitted.append(c) }
        }
        // Then settle cleanly at brightness 200 for 0.35s (21 frames).
        for i in 0..<21 {
            let t = 2.0 + Double(i) * (1.0 / 60.0)
            if let c = detector.consume(makeFrame(time: t, brightness: 200)) { emitted.append(c) }
        }
        if let final = detector.finish() { emitted.append(final) }
        // Must not emit repeated captures every ~0.18s during the ramp; only at most the initial transient + settled screen.
        #expect(emitted.count <= 2)
        #expect(emitted.last?.frame.luma.first == 200)
    }

    @Test func driftSuppressionRecoversAfterResidualSpatialShiftAndStaticHold() {
        var detector = StableStateDetector()
        let width = 120, height = 180
        func makeFrame(time: Double, base: UInt8, patchTopLeft: UInt8? = nil) -> Frame {
            var data = Data(repeating: base, count: width * height)
            if let patch = patchTopLeft {
                // Modify 1 of 36 grid cells (20x30) -> movingAreaRatio = 1/36 (~0.028), inside the 0.02..0.08 gap.
                for y in 0..<30 {
                    for x in 0..<20 {
                        data[y * width + x] = patch
                    }
                }
            }
            return Frame(timestamp: time, width: width, height: height, luma: data)
        }
        var emitted: [StateCandidate] = []
        // 1. Slow uniform ramp to enter drift suppression.
        for i in 0..<25 {
            let t = Double(i) * (1.0 / 60.0)
            let b = UInt8(min(255, 40 + i * 2))
            if let c = detector.consume(makeFrame(time: t, base: b)) { emitted.append(c) }
        }
        // 2. Ramp stops at base=88, one grid cell shifts by +20 luma (108), then holds completely still for 0.50s (30 frames).
        for i in 0..<30 {
            let t = 25.0 / 60.0 + Double(i) * (1.0 / 60.0)
            if let c = detector.consume(makeFrame(time: t, base: 88, patchTopLeft: 108)) { emitted.append(c) }
        }
        if let final = detector.finish() { emitted.append(final) }
        // Must recover from drift suppression and capture the final settled screen.
        #expect(emitted.last?.frame.luma.first == 108)
    }

    /// Shows three pages in turn, with `animate` drawn over them. Returns the captured luma values at the bottom-left pixel.
    private func capturedPages(secondsPerPage: Int, animate: (_ time: Double, _ y: Int, _ page: UInt8) -> UInt8) -> [UInt8] {
        var detector = StableStateDetector()
        var captured: [StateCandidate] = []
        for index in 0..<(3 * secondsPerPage * 60) {
            let time = Double(index) / 60
            var luma = Data(count: 120 * 240)
            for y in 0..<240 {
                let value = animate(time, y, [40, 120, 200][index / (secondsPerPage * 60)])
                for x in 0..<120 { luma[y * 120 + x] = value }
            }
            if let candidate = detector.consume(Frame(timestamp: time, width: 120, height: 240, luma: luma)) { captured.append(candidate) }
        }
        if let final = detector.finish() { captured.append(final) }
        return captured.map { $0.frame.luma[239 * 120] }
    }

    @Test(arguments: [6.0, 15, 40]) func localizedSlowAnimationNeitherHidesNorRepeatsScreens(amplitude: Double) {
        // A banner over one sixth of the screen fades in and out every two seconds.
        let pages = capturedPages(secondsPerPage: 2) { time, y, page in y < 40 ? UInt8(128 + amplitude * sin(time * .pi)) : page }
        #expect(pages == [40, 120, 200])
    }

    @Test func screensBehindAContinuousSlowAnimationAreCaptured() {
        // The background shifts slowly over the whole screen and never settles. Each page keeps its own 80-wide luma range.
        let pages = capturedPages(secondsPerPage: 4) { time, y, page in UInt8(Double(page) + 30 * sin(time * .pi + Double(y) / 40)) }
        #expect(Set(pages.map { Int($0) / 80 }).count == 3)
    }

    @Test func longSlowMotionDoesNotExcuseTheNextTransition() {
        var detector = StableStateDetector()
        var captured: [StateCandidate] = []
        for index in 0..<220 {
            let luma: UInt8 = switch index {
            case ..<150: UInt8(20 + index / 2) // 2.5 s slow change
            case ..<180: UInt8(150 + (index - 150) * 2) // fast cut, then a 0.5 s slow transition
            default: 210
            }
            let frame = Frame(timestamp: Double(index) / 60, width: 120, height: 180, luma: Data(repeating: luma, count: 120 * 180))
            if let candidate = detector.consume(frame) { captured.append(candidate) }
        }
        if let final = detector.finish() { captured.append(final) }
        // The transition runs from 2.5 s to 3 s; only the screen after it is a pause.
        #expect(!captured.contains { (2.5..<3).contains($0.interval.lowerBound) })
        #expect(captured.last?.frame.luma.first == 210)
    }

    @Test func fastPNGPreservesDisplayP3ColorProfileAndDecodedSRGBColors() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let width = 64, height = 64
        let ctx = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        // Vivid Display P3 red-orange where P3 vs sRGB differs significantly (~17+/255).
        ctx.setFillColor(CGColor(colorSpace: p3, components: [0.95, 0.25, 0.15, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let source = try #require(ctx.makeImage())

        let fastURL = folder.appendingPathComponent("fast.png")
        let refURL = folder.appendingPathComponent("ref.png")
        #expect(ScreenshotExporter.writeFastPNG(source, to: fastURL))
        let dest = try #require(CGImageDestinationCreateWithURL(refURL as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, source, nil)
        #expect(CGImageDestinationFinalize(dest))

        let fastImage = try #require(CGImageSourceCreateWithURL(fastURL as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let refImage = try #require(CGImageSourceCreateWithURL(refURL as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })

        // Verify the fast PNG carries an embedded ICC profile.
        let fastICC = fastImage.colorSpace?.copyICCData() as Data?
        #expect(fastICC != nil && !(fastICC?.isEmpty ?? true))

        // Decode both images into sRGB via ColorSync and verify exact color parity.
        func decodeToSRGB(_ image: CGImage) throws -> [UInt8] {
            let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let ok = pixels.withUnsafeMutableBytes { ptr -> Bool in
                guard let c = CGContext(
                    data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                ) else { return false }
                c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            #expect(ok)
            return pixels
        }
        let fastSRGB = try decodeToSRGB(fastImage)
        let refSRGB = try decodeToSRGB(refImage)
        var maxChannelDiff = 0
        for i in stride(from: 0, to: fastSRGB.count, by: 4) {
            for c in 0..<3 {
                maxChannelDiff = max(maxChannelDiff, abs(Int(fastSRGB[i + c]) - Int(refSRGB[i + c])))
            }
        }
        #expect(maxChannelDiff == 0)
    }

    @Test func rotatedNV12FastPathMatchesCoreImageOrientation() throws {
        // Asymmetric 480x640 NV12 buffer (>400px so fast path engages) with distinct brightness in each quadrant.
        let srcW = 480, srcH = 640
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, srcW, srcH,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &pixelBuffer
        )
        #expect(status == kCVReturnSuccess)
        let buffer = try #require(pixelBuffer)

        CVPixelBufferLockBaseAddress(buffer, [])
        let yBase = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for y in 0..<srcH {
            for x in 0..<srcW {
                // Distinct luma per quadrant: TL=40, TR=100, BL=160, BR=220
                let luma: UInt8 = (y < srcH / 2) ? (x < srcW / 2 ? 40 : 100) : (x < srcW / 2 ? 160 : 220)
                yBase[y * yStride + x] = luma
            }
        }
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)?.assumingMemoryBound(to: UInt8.self) {
            let uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(buffer, 1)
            memset(uvBase, 128, uvStride * uvH)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        let generator = FrameProxyGenerator()
        let transforms: [CGAffineTransform] = [
            .identity,
            CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(srcH), ty: 0),
            CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: CGFloat(srcW), ty: CGFloat(srcH)),
            CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: CGFloat(srcW))
        ]
        for transform in transforms {
            let rotation = try #require(VideoDecoder.quarterTurns(for: transform))
            let fast = try #require(generator.makeFrameFromNV12(pixelBuffer: buffer, rotation: rotation, timestamp: 0))
            let ci = CIImage(cvPixelBuffer: buffer).transformed(by: transform)
            let ref = try #require(generator.makeFrame(image: ci, timestamp: 0))
            #expect(fast.width == ref.width)
            #expect(fast.height == ref.height)
            // Verify each quadrant's center matches orientation (not 180-degree flipped).
            let points = [
                (fast.width / 4, fast.height / 4),
                (3 * fast.width / 4, fast.height / 4),
                (fast.width / 4, 3 * fast.height / 4),
                (3 * fast.width / 4, 3 * fast.height / 4)
            ]
            for (px, py) in points {
                let fastVal = Int(fast.luma[py * fast.width + px])
                let refVal = Int(ref.luma[py * ref.width + px])
                // Video-range Y (16..235) vs full-range CoreImage luma differs slightly (~15) in scale,
                // whereas a 180° flip swaps 40 <-> 220 (~180 difference) or 100 <-> 160 (~60 difference).
                #expect(abs(fastVal - refVal) < 25)
            }
        }
    }

    @Test func sameStateDoesNotIgnoreBottomBandControlChanges() {
        let lines = ["Header", "Item A", "Item B", "Item C", "Continue"].enumerated().map { idx, text in
            ScreenVisionFallback.TextLine(
                text: text,
                box: CGRect(x: 0.1, y: 0.85 - Double(idx) * 0.18, width: 0.5, height: 0.03),
                confidence: 0.98
            )
        }
        let pixelsA = [UInt8](repeating: 240, count: 128 * 256 * 4)
        var pixelsB = pixelsA
        // Flip a button/badge in the bottom 18% band (rows 220..<245) from light gray (240) to saturated dark (20).
        for y in 220..<245 {
            for x in 20..<108 {
                let offset = (y * 128 + x) * 4
                pixelsB[offset] = 20
                pixelsB[offset + 1] = 20
                pixelsB[offset + 2] = 20
            }
        }
        let a = ScreenVisionFallback.Recognition(title: "Header", pickerName: nil, lines: lines, titleConfidence: 1, pixels: pixelsA)
        let b = ScreenVisionFallback.Recognition(title: "Header", pickerName: nil, lines: lines, titleConfidence: 1, pixels: pixelsB)
        #expect(a.sameState(as: b) != true)
    }
}
