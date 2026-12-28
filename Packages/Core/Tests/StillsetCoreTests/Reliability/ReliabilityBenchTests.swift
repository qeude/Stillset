import Foundation
import ImageIO
import Testing
@testable import StillsetCore

/// Opt-in: draws recordings whose screens are known, then counts what the analysis missed, repeated or confused.
/// `STILLSET_BENCH` lists the parts to run: detection, ocr, catalog, model, naming, pairs.
@Suite(.serialized) struct ReliabilityBenchTests {
    private static let parts = Set((ProcessInfo.processInfo.environment["STILLSET_BENCH"] ?? "").split(separator: ",").map(String.init))
    private static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("StillsetReliability", isDirectory: true)

    private struct Recording {
        let film: ReliabilityFilm
        let url: URL
        let isHeldOut: Bool
    }

    private static func recordings() async throws -> [Recording] {
        let only = ProcessInfo.processInfo.environment["STILLSET_BENCH_FILMS"].map { Set($0.split(separator: ",").map(String.init)) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let films = ReliabilityScenes.tuning.map { ($0, false) } + ReliabilityScenes.heldOut.map { ($0, true) }
        var recordings: [Recording] = []
        for (film, isHeldOut) in films where only?.contains(film.name) ?? true {
            let url = folder.appendingPathComponent("\(film.name).mov")
            if !FileManager.default.fileExists(atPath: url.path) {
                let partial = folder.appendingPathComponent("\(film.name)-\(UUID().uuidString).mov")
                try await film.write(to: partial)
                try FileManager.default.moveItem(at: partial, to: url)
            }
            recordings.append(Recording(film: film, url: url, isHeldOut: isHeldOut))
        }
        return recordings
    }

    @Test(.enabled(if: parts.contains("detection"))) func detection() async throws {
        for heldOut in [false, true] {
            var expected = 0, missed = 0, repeated = 0, transitions = 0
            for recording in try await Self.recordings() where recording.isHeldOut == heldOut {
                let result = try await AnalysisPipeline.run(url: recording.url, onProgress: { _ in })
                let times = result.states.map(\.representativeTimestamp)
                // Consecutive moments of one state are one stop. A frame may round to the neighboring moment.
                var stops: [(state: String, range: Range<Double>, isRequired: Bool)] = []
                for moment in recording.film.moments {
                    if let last = stops.last, last.state == moment.state, last.range.upperBound == moment.range.lowerBound {
                        stops[stops.count - 1] = (last.state, last.range.lowerBound..<moment.range.upperBound, last.isRequired || moment.isRequired)
                    } else { stops.append((moment.state, moment.range, moment.isRequired)) }
                }
                // The first and last frames of a transition still look like the screen next to them.
                let edge = 0.034
                func stop(at time: Double) -> Int? {
                    stops.firstIndex { $0.range.contains(time + 0.004) }
                        ?? stops.firstIndex { $0.range.lowerBound - edge <= time && time <= $0.range.upperBound + edge }
                }
                let matches = times.map(stop)
                let counts = stops.indices.map { index in matches.filter { $0 == index }.count }
                let lost = zip(stops, counts).filter { $0.0.isRequired && $0.1 == 0 }.map { "\($0.0.state)@\(Self.seconds($0.0.range.lowerBound))" }
                let extra = counts.map { max(0, $0 - 1) }.reduce(0, +)
                let moving = zip(times, matches).filter { $0.1 == nil }.map(\.0)
                let optional = zip(stops, counts).filter { !$0.0.isRequired }.map(\.1).reduce(0, +)
                expected += stops.filter(\.isRequired).count
                missed += lost.count; repeated += extra; transitions += moving.count
                print("BENCH detection \(recording.film.name): captures=\(times.count) expected=\(stops.filter(\.isRequired).count) missed=\(lost.count) repeated=\(extra) transition=\(moving.count) optional=\(optional) lost=\(lost.joined(separator: ",")) moving=\(moving.map(Self.seconds).joined(separator: ",")) times=\(times.map(Self.seconds).joined(separator: ","))")
            }
            print("BENCH detection TOTAL \(heldOut ? "held-out" : "tuning"): expected=\(expected) missed=\(missed) repeated=\(repeated) transition=\(transitions)")
        }
    }

    private static func seconds(_ value: Double) -> String { String(format: "%.2f", value) }

    /// One original PNG per required moment, whatever the detector does.
    private static func captures(_ recording: Recording, in folder: URL) async throws -> (moments: [ReliabilityFilm.Moment], files: [URL]) {
        let moments = recording.film.moments.filter(\.isRequired)
        let states = moments.map { moment in
            let middle = (((moment.range.lowerBound + moment.range.upperBound) / 2) * 60).rounded() / 60
            return UIState(interval: moment.range, representativeTimestamp: middle, stabilityScore: 1)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (moments, try await ScreenshotExporter.export(states: states, from: recording.url, to: folder, onScreenshot: { _, _ in }))
    }

    @Test(.enabled(if: parts.contains("ocr"))) func recognition() async throws {
        for heldOut in [false, true] {
            var total = 0, found = 0, elapsed = Duration.zero, images = 0
            for recording in try await Self.recordings() where recording.isHeldOut == heldOut {
                let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: output) }
                let (moments, files) = try await Self.captures(recording, in: output)
                var lost: Set<String> = []
                for (moment, file) in zip(moments, files) {
                    let start = ContinuousClock.now
                    let read = try await ScreenVisionFallback.recognize(file).lines.map { Self.letters($0.text) }.joined(separator: " ")
                    elapsed += start.duration(to: .now)
                    images += 1
                    // Single symbols, keyboard letters and the status bar carry no information here.
                    let wanted = Set(moment.texts.filter { Self.letters($0).count >= 2 && !$0.hasPrefix("9:4") })
                    let missing = wanted.filter { !read.contains(Self.letters($0)) }
                    total += wanted.count; found += wanted.count - missing.count
                    lost.formUnion(missing)
                }
                print("BENCH ocr \(recording.film.name): lost=\(lost.sorted().joined(separator: " | "))")
            }
            print("BENCH ocr TOTAL \(heldOut ? "held-out" : "tuning"): found=\(found)/\(total) perImage=\(elapsed / max(1, images))")
        }
    }

    private static func letters(_ text: String) -> String {
        String(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber })
    }

    @Test(.enabled(if: parts.contains("catalog") || parts.contains("model"))) func grouping() async throws {
        let useModel = Self.parts.contains("model")
        for heldOut in [false, true] {
            var merged = 0, split = 0, mixedScreens = 0, splitScreens = 0, wrongNames = 0, captures = 0, elapsed = Duration.zero
            for recording in try await Self.recordings() where recording.isHeldOut == heldOut {
                let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: output) }
                let (moments, files) = try await Self.captures(recording, in: output)
                let start = ContinuousClock.now
                let labels = try await ScreenCatalogAnalyzer().analyze(fileURLs: files, useFoundationModels: useModel).classifications
                elapsed += start.duration(to: .now)
                var notes: [String] = []
                for index in moments.indices {
                    for other in moments.indices where other < index {
                        let pair = "\(moments[other].state)~\(moments[index].state)"
                        switch (moments[index].state == moments[other].state, labels[index].stateID == labels[other].stateID) {
                        case (false, true): merged += 1; notes.append("merged:\(pair)")
                        case (true, false): split += 1; notes.append("split:\(pair)")
                        default: break
                        }
                        switch (moments[index].screen == moments[other].screen, labels[index].screenID == labels[other].screenID) {
                        case (false, true): mixedScreens += 1; notes.append("mixed:\(pair)")
                        case (true, false): splitScreens += 1
                        default: break
                        }
                    }
                    let name = labels[index].name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                    if !moments[index].names.contains(where: name.contains) { wrongNames += 1; notes.append("name:\(moments[index].state)=\(labels[index].name)") }
                }
                captures += moments.count
                print("BENCH catalog \(recording.film.name): names=\(Array(Set(labels.map(\.name))).sorted()) \(notes.joined(separator: " ; "))")
            }
            print("BENCH catalog TOTAL \(heldOut ? "held-out" : "tuning") model=\(useModel): captures=\(captures) statesMerged=\(merged) statesSplit=\(split) screensMixed=\(mixedScreens) screensSplit=\(splitScreens) wrongNames=\(wrongNames) time=\(elapsed)")
        }
    }

    private static func still(_ draw: ReliabilityFilm.Draw, named name: String, in folder: URL, size: CGSize = CGSize(width: 393, height: 852), scale: CGFloat = 3) throws -> URL {
        let canvas = Canvas(size: size, scale: scale)
        draw(canvas)
        let url = folder.appendingPathComponent("\(name).png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(canvas.context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    /// Screens without a heading, as one recording each time, then alone.
    @Test(.enabled(if: parts.contains("naming"))) func naming() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (part, screens) in [("tuning", ReliabilityScenes.untitledTuning), ("held-out", ReliabilityScenes.untitledHeldOut)] {
            let files = try screens.map { try Self.still($0.draw, named: $0.id, in: folder) }
            var wrong = 0, leaked = 0, elapsed = Duration.zero, notes: [String] = []
            for order in [Array(screens.indices), Array(screens.indices.reversed())] {
                let start = ContinuousClock.now
                let labels = try await ScreenCatalogAnalyzer().analyze(fileURLs: order.map { files[$0] }).classifications
                elapsed += start.duration(to: .now)
                for (index, label) in zip(order, labels) {
                    let name = label.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                    if !screens[index].names.contains(where: name.contains) { wrong += 1 }
                    if screens[index].avoided.contains(where: name.contains) { leaked += 1 }
                    notes.append("\(screens[index].id)=\(label.name)")
                }
            }
            print("BENCH naming TOTAL \(part): wrong=\(wrong)/\(files.count * 2) private=\(leaked) time=\(elapsed) \(notes.joined(separator: " ; "))")
        }
    }

    /// Pairs of neighboring moments, which are the hardest to tell apart.
    @Test(.enabled(if: parts.contains("pairs"))) func pairs() async throws {
        for heldOut in [false, true] {
            var merged: [String] = [], split: [String] = [], total = 0
            for recording in try await Self.recordings() where recording.isHeldOut == heldOut {
                let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: output) }
                let (moments, files) = try await Self.captures(recording, in: output)
                var pairs = moments.indices.dropFirst().map { ($0 - 1, $0) }
                for index in moments.indices { if let twin = moments[..<index].lastIndex(where: { $0.state == moments[index].state }) { pairs.append((twin, index)) } }
                for (first, second) in pairs where moments[first].screen == moments[second].screen {
                    let same = try await ScreenSemanticNamer.sameContent(files[first], files[second])
                    total += 1
                    let pair = "\(moments[first].state)~\(moments[second].state)"
                    if same, moments[first].state != moments[second].state { merged.append(pair) }
                    if !same, moments[first].state == moments[second].state { split.append(pair) }
                }
            }
            print("BENCH pairs TOTAL \(heldOut ? "held-out" : "tuning"): total=\(total) merged=\(merged.count) split=\(split.count) \(merged.joined(separator: " ")) / \(split.joined(separator: " "))")
        }
    }
}
