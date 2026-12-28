import Accelerate
import CoreGraphics
import Foundation
import Testing
@testable import StillsetCore

struct LocalChangeTests {
    private typealias Box = (x: Int, y: Int, width: Int, height: Int, luma: UInt8)
    private static let width = 184, height = 400

    /// A light page with lines of text, and boxes drawn over it.
    private static func page(_ boxes: [Box]) -> Data {
        var pixels = Data(repeating: 235, count: width * height)
        func fill(_ box: Box) {
            for y in box.y..<(box.y + box.height) { for x in box.x..<(box.x + box.width) { pixels[y * width + x] = box.luma } }
        }
        for row in 1..<16 { for word in 0..<9 { fill((12 + word * 12, 20 + row * 23, 5 + (word + row) % 5, 6, 40)) } }
        boxes.forEach(fill)
        return pixels
    }

    /// Shows each scene for its duration at 30 frames per second. Returns the luma of the captured frames.
    private static func captures(_ scenes: [(seconds: Double, frame: (Double) -> Data)]) -> [Data] {
        var detector = StableStateDetector(), captured: [StateCandidate] = [], index = 0
        for scene in scenes {
            for _ in 0..<Int((scene.seconds * 30).rounded()) {
                let time = Double(index) / 30
                captured += detector.consume(Frame(timestamp: time, width: width, height: height, luma: scene.frame(time)))
                index += 1
            }
        }
        captured += detector.finish()
        return captured.map(\.frame.luma)
    }

    private static func still(_ boxes: [Box]) -> (Double) -> Data {
        let pixels = page(boxes)
        return { _ in pixels }
    }

    private static let switchOff: Box = (150, 200, 22, 13, 200), switchOn: Box = (150, 200, 22, 13, 120)
    private static let checkmarks: [Box] = [(160, 90, 7, 7, 40), (160, 182, 7, 7, 40)]
    private static let otherPage: Box = (0, 60, 184, 300, 90)

    @Test func aSmallLastingChangeIsCaptured() {
        #expect(Self.captures([(1, Self.still([Self.switchOff])), (1, Self.still([Self.switchOn]))])
            == [Self.page([Self.switchOff]), Self.page([Self.switchOn])])
        #expect(Self.captures(Self.checkmarks.map { (1, Self.still([$0])) }) == Self.checkmarks.map { Self.page([$0]) })
    }

    @Test func aChangeJustBeforeATransitionIsCapturedButATapHighlightIsNot() {
        #expect(Self.captures([(1, Self.still([Self.switchOff])), (0.35, Self.still([Self.switchOn])), (1, Self.still([Self.otherPage]))]).count == 3)
        #expect(Self.captures([(1, Self.still([Self.switchOff])), (0.1, Self.still([Self.switchOn])), (1, Self.still([Self.otherPage]))]).count == 2)
    }

    @Test func aBlinkingCursorTheClockAndAScrollBarAreNotChanges() {
        #expect(Self.captures([(2.5, { time in Self.page(time.truncatingRemainder(dividingBy: 1) < 0.5 ? [(60, 120, 1, 10, 90)] : []) })]).count == 1)
        #expect(Self.captures([(1, Self.still([(20, 8, 20, 6, 40)])), (1, Self.still([(24, 8, 20, 6, 40)]))]).count == 1)
        #expect(Self.captures([(0.6, Self.still([(180, 60, 2, 80, 120)])), (1, Self.still([]))]).count == 1)
    }

    /// A wide page: `page` turned on its side, which keeps the lines and boxes. x and y are swapped.
    private static func widePage(_ boxes: [Box]) -> Data {
        let tall = page(boxes)
        var wide = Data(count: tall.count)
        for y in 0..<height { for x in 0..<width { wide[x * height + y] = tall[y * width + x] } }
        return wide
    }

    @Test func theMousePointerIsNotAChangeButWhatItClicksIs() {
        func pointer(_ x: Double, _ y: Double) -> Box { (Int(x), Int(y), 6, 5, 0) }
        let off = Self.switchOff, on = Self.switchOn
        var detector = StableStateDetector(), starts: [TimeInterval] = []
        for index in 0..<144 {
            let time = Double(index) / 30
            // Goes to the switch at 1 s, clicks at 2.4 s, leaves at 3.4 s.
            let there = 1 - pow(1 - min(1, max(0, (time - 1) / 0.4)), 3), away = 1 - pow(1 - min(1, max(0, (time - 3.4) / 0.4)), 3)
            let position = pointer(30 + 128 * there - 118 * away, 60 + 142 * there + 128 * away)
            let luma = Self.widePage([time < 2.4 ? off : on, position])
            starts += detector.consume(Frame(timestamp: time, width: Self.height, height: Self.width, luma: luma)).map(\.interval.lowerBound)
        }
        starts += detector.finish().map(\.interval.lowerBound)
        #expect(starts.count == 2 && (2.4...2.6).contains(starts[1]), "\(starts)")
    }

    @Test func aKeyThatLightsUpDoesNotHideWhatItTypes() {
        let letter: Box = (60, 120, 6, 6, 40), key: Box = (90, 330, 12, 14, 120)
        #expect(Self.captures([(1, Self.still([])), (0.1, Self.still([key])), (0.1, Self.still([key, letter])), (1, Self.still([letter]))])
            == [Self.page([]), Self.page([letter])])
    }

    @Test func typingIsCapturedOnceItIsDone() {
        let letters: [Box] = (0..<8).map { (20 + $0 * 7, 306, 4, 6, 40) }
        let typing = (1...8).map { count in (seconds: 0.18, frame: Self.still(Array(letters.prefix(count)))) }
        #expect(Self.captures([(1, Self.still([]))] + typing + [(1, Self.still(letters))]) == [Self.page([]), Self.page(letters)])
    }

    @Test func aTimerDoesNotAddACapturePerSecond() {
        // A digit changes shape every second for 7 seconds.
        let captured = Self.captures([(7, { time in Self.page([(150, 300, 3 + Int(time) % 3, 7, 40)]) })])
        #expect(captured.count <= 3)
    }

    @Test func aRegionIsWatchedAgainWhenItsAnimationEnds() {
        func card(_ luma: UInt8) -> Box { (0, 67, 153, 133, luma) }
        let captured = Self.captures([
            (1.2, { time in Self.page([card(UInt8(90 + Int(time * 60) % 8 * 20))]) }),
            (2, Self.still([card(200)])), (1.5, Self.still([card(90)]))
        ])
        #expect(captured.suffix(2) == [Self.page([card(200)]), Self.page([card(90)])])
    }

    @Test func aColorChangeWithTheSameBrightnessIsCaptured() {
        let columns = 23, rows = 50, luma = Self.page([])
        var red = [UInt8](repeating: 128, count: columns * rows * 2)
        red[(20 * columns + 10) * 2 + 1] = 200
        var detector = StableStateDetector(), count = 0
        for index in 0..<120 {
            var frame = Frame(timestamp: Double(index) / 60, width: Self.width, height: Self.height, luma: luma)
            frame.chroma = index < 60 ? [UInt8](repeating: 128, count: red.count) : red
            count += detector.consume(frame).count
        }
        #expect(count + detector.finish().count == 2)
    }

    @Test func cellColorsAreAveragedInPlace() throws {
        // The right half of the plane has another Cr.
        var plane = (0..<24).flatMap { _ in (0..<40).flatMap { x -> [UInt8] in [100, x < 20 ? 90 : 180] } }
        let colors = try #require(plane.withUnsafeMutableBytes { bytes in
            var buffer = vImage_Buffer(data: bytes.baseAddress, height: 24, width: 40, rowBytes: 80)
            return FrameProxyGenerator.cellColors(&buffer, columns: 4, rows: 3)
        })
        for row in 0..<3 {
            #expect(colors[row * 8 + 1] <= 95 && colors[row * 8 + 7] >= 175)
            #expect((0..<4).allSatisfy { abs(Int(colors[row * 8 + $0 * 2]) - 100) <= 1 })
        }
    }

    // MARK: Headings and states

    @Test func theBackButtonIsNotTheHeading() {
        let back = CGRect(x: 0.07, y: 0.895, width: 0.18, height: 0.02), body = CGRect(x: 0.05, y: 0.7, width: 0.4, height: 0.02)
        let centered = CGRect(x: 0.36, y: 0.895, width: 0.28, height: 0.02), large = CGRect(x: 0.05, y: 0.84, width: 0.5, height: 0.04)
        #expect(ScreenVisionFallback.pageHeading([back, centered, body], isWide: false) == 1)
        #expect(ScreenVisionFallback.pageHeading([back, large, body], isWide: false) == 1)
        #expect(ScreenVisionFallback.pageHeading([large, body], isWide: false) == 0)
    }

    @Test func theHeadingOfAWindowIsItsLargestText() {
        let menu = CGRect(x: 0.03, y: 0.97, width: 0.04, height: 0.015), sidebar = CGRect(x: 0.13, y: 0.8, width: 0.05, height: 0.017)
        let heading = CGRect(x: 0.3, y: 0.82, width: 0.08, height: 0.033)
        #expect(ScreenVisionFallback.pageHeading([menu, heading, sidebar], isWide: true) == 1)
        #expect(ScreenVisionFallback.pageHeading([menu, sidebar], isWide: true) == nil)
        // The OCR measures the same line a little differently from one capture to the next.
        let twin = CGRect(x: 0.3, y: 0.6, width: 0.08, height: 0.0335)
        #expect(ScreenVisionFallback.pageHeading([menu, heading, sidebar, sidebar, twin], isWide: true) == 1)
    }

    @Test func aGreetingOrASearchFieldIsNotAHeading() {
        let body = [CGRect(x: 0.05, y: 0.6, width: 0.4, height: 0.019), CGRect(x: 0.05, y: 0.5, width: 0.4, height: 0.019)]
        #expect(!ScreenVisionFallback.isProminent(CGRect(x: 0.1, y: 0.89, width: 0.4, height: 0.019), among: body, isWide: false))
        #expect(ScreenVisionFallback.isProminent(CGRect(x: 0.35, y: 0.895, width: 0.3, height: 0.02), among: body, isWide: false))
        #expect(ScreenVisionFallback.isProminent(CGRect(x: 0.05, y: 0.84, width: 0.4, height: 0.04), among: body, isWide: false))
    }

    @Test func aMovedCheckmarkIsAnotherStateEvenWhenTheTextIsTheSame() {
        let texts = ["Langue", "Français", "English", "Deutsch", "Español"]
        func recognition(_ check: Box) -> ScreenVisionFallback.Recognition {
            var recognition = ScreenVisionFallback.Recognition(title: "Langue", pickerName: nil, lines: texts.enumerated().map { index, text in
                .init(text: text, box: CGRect(x: 0.06, y: 0.9 - Double(index) * 0.1, width: 0.3, height: 0.02), confidence: 1)
            }, titleConfidence: 1, pixels: [UInt8](repeating: 255, count: 128 * 256 * 4))
            recognition.proxy = Frame(timestamp: 0, width: Self.width, height: Self.height, luma: Self.page([check]))
            return recognition
        }
        #expect(recognition(Self.checkmarks[0]).sameState(as: recognition(Self.checkmarks[1])) == false)
        #expect(recognition(Self.checkmarks[0]).sameState(as: recognition(Self.checkmarks[0])) == true)
    }

    @Test func aKindWrittenAsANameIsReadable() {
        #expect(ScreenSemanticNamer.validatedName("productPage") == ScreenKind.productPage.name)
        #expect(ScreenSemanticNamer.validatedName("expense tracker") == "Expense tracker")
        #expect(ScreenSemanticNamer.validatedName("screen") == nil)
    }

    @Test(arguments: ["en", "fr"]) func everyKindOfScreenIsTranslated(language: String) throws {
        let path = try #require(Bundle.module.path(forResource: language, ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        let names = ScreenKind.allCases.compactMap(\.name)
        #expect(names.count == 26)
        for name in names { #expect(bundle.localizedString(forKey: name, value: "missing", table: nil) != "missing") }
    }
}
