import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Synchronization
import Testing
import StillsetCore
@testable import StillsetFeatures

/// Opt-in timing of the import path the app runs: decoding, PNG export and recognition overlap.
/// The digest covers states, PNG pixels and screens, so two versions can be compared on the same recording.
struct AnalysisProfileTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STILLSET_PROFILE_IMPORT"] == "1"
        && ProcessInfo.processInfo.environment["STILLSET_PROFILE_VIDEO"] != nil))
    func profileImport() async throws {
        let video = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["STILLSET_PROFILE_VIDEO"]))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // The app does this at launch.
        await ScreenCatalogAnalyzer.prewarmVision()

        let work = SessionProcessing().importLanes[0]
        let prepared = ScreenCatalogAnalyzer.PreparedRecognition()
        let first = Mutex<ContinuousClock.Instant?>(nil)
        let start = ContinuousClock.now
        let captures = IncrementalCaptures(videoURL: video, folderURL: folder, preparedRecognition: prepared, work: work) { _ in
            first.withLock { $0 = $0 ?? .now }
        }
        let result = try await AnalysisPipeline.run(url: video, work: work, onProgress: { _ in },
            onDetectedScreens: { try await captures.append($0) })
        let decoded = ContinuousClock.now
        let files = try await captures.finish().map(\.fileURL)
        let exported = ContinuousClock.now
        let catalog = try await ScreenCatalogAnalyzer().analyze(fileURLs: files, work: work,
            useFoundationModels: false, preparedRecognition: prepared)
        let end = ContinuousClock.now
        let firstCapture = try #require(first.withLock { $0 })

        var hash = SHA256()
        for (index, state) in result.states.enumerated() {
            hash.update(data: Data("\(state.interval) \(state.representativeTimestamp) \(state.stabilityScore) \(catalog.classifications[index])".utf8))
            let source = try #require(CGImageSourceCreateWithURL(files[index] as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            hash.update(data: try #require(image.dataProvider?.data) as Data)
        }
        let digest = hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
        if ProcessInfo.processInfo.environment["STILLSET_PROFILE_INTERVALS"] == "1" {
            print("Stillset intervals:", result.states.map { String(format: "%.2f-%.2f", $0.interval.lowerBound, $0.interval.upperBound) }.joined(separator: " "))
        }
        print("Stillset import: total=\(start.duration(to: end)), firstCapture=\(start.duration(to: firstCapture)), decode=\(start.duration(to: decoded)), exportTail=\(decoded.duration(to: exported)), catalogTail=\(exported.duration(to: end)), video=\(result.duration)s, captures=\(files.count), states=\(Set(catalog.classifications.map(\.stateID)).count), screens=\(Set(catalog.classifications.map(\.screenID)).count), digest=\(digest)")
    }
}
