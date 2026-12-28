import CryptoKit
import Foundation
import ImageIO
import OSLog
import Synchronization

public struct ScreenClassification: Sendable, Equatable {
    public let screenID: Int
    public let name: String
    public let stateID: Int

    public init(screenID: Int, name: String, stateID: Int? = nil) {
        self.screenID = screenID
        self.name = name.replacingOccurrences(of: "—", with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        self.stateID = stateID ?? screenID
    }
}

public struct ScreenCatalog: Sendable {
    public let classifications: [ScreenClassification]
    public let usedContextualNaming: Bool
    public let visionNames: Int
    public let recognitionFailures: Int
    public let errorDescription: String?

    public init(classifications: [ScreenClassification], usedContextualNaming: Bool,
                visionNames: Int, recognitionFailures: Int, errorDescription: String?) {
        self.classifications = classifications
        self.usedContextualNaming = usedContextualNaming
        self.visionNames = visionNames
        self.recognitionFailures = recognitionFailures
        self.errorDescription = errorDescription
    }
}

actor ScreenRecognitionCache {
    static let shared = ScreenRecognitionCache()
    // About 140 KB per screen plus its compressed grayscale thumbnail, which depends on the content.
    private let maximumEntries = 512
    private let maximumBytes = 128 * 1024 * 1024
    private var values: [SHA256.Digest: ScreenCatalogAnalyzer.Evidence] = [:]
    private var order: [SHA256.Digest] = []
    private var byteCount = 0

    func values(for digests: [SHA256.Digest]) -> [SHA256.Digest: ScreenCatalogAnalyzer.Evidence] {
        Dictionary(uniqueKeysWithValues: Set(digests).compactMap { digest in
            values[digest].map { (digest, $0) }
        })
    }

    func insert(_ evidence: ScreenCatalogAnalyzer.Evidence, for digest: SHA256.Digest) {
        guard values[digest] == nil, evidence.recognition != nil else { return }
        let size = Self.estimatedSize(evidence)
        guard size <= maximumBytes else { return }
        while order.count >= maximumEntries || byteCount + size > maximumBytes {
            let removed = order.removeFirst()
            if let value = values.removeValue(forKey: removed) {
                byteCount -= Self.estimatedSize(value)
            }
        }
        order.append(digest)
        values[digest] = evidence
        byteCount += size
    }

    private static func estimatedSize(_ evidence: ScreenCatalogAnalyzer.Evidence) -> Int {
        let recognitionSize: Int
        if let recognition = evidence.recognition {
            recognitionSize = recognition.pixels.count + (recognition.proxy?.luma.count ?? 0) + (recognition.title?.utf8.count ?? 0)
                + (recognition.pickerName?.utf8.count ?? 0)
                + recognition.lines.reduce(0) { $0 + $1.rowPixels.count + $1.text.utf8.count + 128 }
        } else {
            recognitionSize = 0
        }
        return evidence.comparisonPixels.count + (evidence.grayscale?.data.count ?? 0) + recognitionSize
    }
}

/// Screen identity is metadata: every input keeps its occurrence and original PNG.
public actor ScreenCatalogAnalyzer {
    private var previousDigests: [SHA256.Digest] = []
    private var previousCatalog: ScreenCatalog?
    private var previousContextualNaming = false
    private var previousFoundationModels = true
    private var previousSources: [Int] = []
    private var previousNames: [Int: ScreenNameResult] = [:]
    private var comparisons: [Set<SHA256.Digest>: Bool] = [:]
    private let recognitionOperation: (@Sendable (URL) async throws -> ScreenVisionFallback.Recognition)?
    private let recognitionCache: ScreenRecognitionCache
    private var completeEvidence: [SHA256.Digest: Evidence] = [:]

    struct Evidence: Sendable {
        let comparisonPixels: [UInt8]
        /// The recognition thumbnail in gray, so micro-scroll checks do not decode the PNG again.
        var grayscale: CompressedGrayscale? = nil
        let recognition: ScreenVisionFallback.Recognition?
        var recognitionFailure: DiagnosticFailure? = nil
    }

    typealias Thumbnail = @Sendable (Data) throws -> CGImage
    typealias Recognition = @Sendable (Data, CGImage) async throws -> ScreenVisionFallback.Recognition

    /// Global bounded concurrency gate for Vision OCR so catalog workers, prepared OCR, and background prefetch
    /// never exceed 2 concurrent Vision/ANE extractions process-wide.
    private actor VisionConcurrencyGate {
        static let shared = VisionConcurrencyGate(limit: 2)
        private let limit: Int
        private var active = 0
        private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

        init(limit: Int) { self.limit = limit }

        func withPermit<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
            try await acquire()
            defer { release() }
            return try await operation()
        }

        private func acquire() async throws {
            try Task.checkCancellation()
            if active < limit {
                active += 1
                return
            }
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if active < limit {
                        active += 1
                        continuation.resume()
                    } else {
                        waiters.append((id, continuation))
                    }
                }
            } onCancel: {
                Task { await self.cancelWaiter(id) }
            }
        }

        private func cancelWaiter(_ id: UUID) {
            guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(throwing: CancellationError())
        }

        private func release() {
            if !waiters.isEmpty {
                let next = waiters.removeFirst()
                next.continuation.resume()
            } else {
                active = max(0, active - 1)
            }
        }
    }

    nonisolated static func extractEvidence(_ data: Data, thumbnail: Thumbnail, recognize: Recognition) async throws -> Evidence {
        try await VisionConcurrencyGate.shared.withPermit {
            try Task.checkCancellation()
            let image = try thumbnail(data)
            let pixels = try comparisonPixels(image)
            let gray = try? CompressedGrayscale(grayscale(image))
            do {
                let recognition = try await recognize(data, image)
                try Task.checkCancellation()
                return Evidence(comparisonPixels: pixels, grayscale: gray, recognition: recognition)
            } catch is CancellationError { throw CancellationError() }
            catch { return Evidence(comparisonPixels: pixels, grayscale: gray, recognition: nil, recognitionFailure: .classify(error)) }
        }
    }

    /// Prewarms Vision OCR / ANE pipelines on app launch so the first dropped video does not pay cold-start compilation.
    public nonisolated static func prewarmVision() async {
        guard let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let image = ctx.makeImage() else { return }
        _ = try? await VisionConcurrencyGate.shared.withPermit {
            try await ScreenVisionFallback.recognize(image)
        }
    }

    /// Warms the shared recognition cache for an exported PNG while decoding/export continues.
    public nonisolated static func prefetchEvidence(fileURL: URL) async {
        guard !Task.isCancelled else { return }
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let digest = SHA256.hash(data: data)
        if await ScreenRecognitionCache.shared.values(for: [digest])[digest] != nil { return }
        guard let evidence = try? await extractEvidence(
            data,
            thumbnail: Self.proxyImage,
            recognize: { _, image in try await ScreenVisionFallback.recognize(image) }
        ), !Task.isCancelled, evidence.recognition != nil else { return }
        await ScreenRecognitionCache.shared.insert(evidence, for: digest)
    }

    /// One import's first PNG recognition. Cancellation is terminal, including before start.
    public final class PreparedRecognition: Sendable {
        private enum State {
            case idle
            case pending(SHA256.Digest?, Task<Evidence, Error>)
            case cancelled(Task<Evidence, Error>?)
        }

        private let state = Mutex<State>(.idle)
        private let recognize: Recognition
        private let thumbnail: Thumbnail

        public init() {
            recognize = { _, image in try await ScreenVisionFallback.recognize(image) }
            thumbnail = ScreenCatalogAnalyzer.proxyImage
        }

        init(recognize: @escaping @Sendable (Data) async throws -> ScreenVisionFallback.Recognition) {
            self.recognize = { data, _ in try await recognize(data) }
            thumbnail = ScreenCatalogAnalyzer.proxyImage
        }

        init(recognizeImage: @escaping Recognition, thumbnail: @escaping Thumbnail = ScreenCatalogAnalyzer.proxyImage) {
            recognize = recognizeImage
            self.thumbnail = thumbnail
        }

        /// Starts at most once, using an immutable snapshot of the exported PNG.
        public func start(fileURL: URL, work: ProcessingLane = .standalone()) {
            state.withLock { state in
                guard case .idle = state else { return }
                guard !Task.isCancelled else { state = .cancelled(nil); return }
                let snapshot = Result { try Data(contentsOf: fileURL) }
                let digest = try? snapshot.map { SHA256.hash(data: $0) }.get()
                let recognize = recognize
                let thumbnail = thumbnail
                state = .pending(digest, Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    return try await work.perform {
                        try await ScreenCatalogAnalyzer.extractEvidence(snapshot.get(), thumbnail: thumbnail, recognize: recognize)
                    }
                })
            }
        }

        public func cancel() {
            state.withLock { state in
                if case let .pending(_, task) = state {
                    task.cancel()
                    state = .cancelled(task)
                } else if case .idle = state { state = .cancelled(nil) }
            }
        }

        public func cancelAndDrain() async {
            cancel()
            let task = state.withLock { state in
                if case let .cancelled(task) = state { return task }
                return nil
            }
            if let task { _ = await task.result }
        }

        fileprivate func task(matching digest: SHA256.Digest?) async throws -> Task<Evidence, Error>? {
            let (task, matches) = try state.withLock { state -> (Task<Evidence, Error>?, Bool) in
                switch state {
                case .idle: return (nil, false)
                case .cancelled: throw CancellationError()
                case let .pending(preparedDigest, task):
                    if let digest, digest == preparedDigest { return (task, true) }
                    task.cancel()
                    state = .cancelled(task)
                    return (task, false)
                }
            }
            if matches { return task }
            if let task { _ = await task.result }
            try Task.checkCancellation()
            return nil
        }
    }

    private let recognize: Recognition
    private let thumbnail: Thumbnail

    public init() {
        recognize = { _, image in try await ScreenVisionFallback.recognize(image) }
        thumbnail = Self.proxyImage
        recognitionOperation = nil
        recognitionCache = .shared
    }

    init(recognize: @escaping @Sendable (Data) async throws -> ScreenVisionFallback.Recognition) {
        self.recognize = { data, _ in try await recognize(data) }
        thumbnail = Self.proxyImage
        recognitionOperation = nil
        recognitionCache = .init()
    }

    init(recognizeImage: @escaping Recognition, thumbnail: @escaping Thumbnail = ScreenCatalogAnalyzer.proxyImage) {
        recognize = recognizeImage
        self.thumbnail = thumbnail
        recognitionOperation = nil
        recognitionCache = .init()
    }

    init(recognitionOperation: @escaping @Sendable (URL) async throws -> ScreenVisionFallback.Recognition,
         recognitionCache: ScreenRecognitionCache = .init()) {
        self.recognitionOperation = recognitionOperation
        self.recognitionCache = recognitionCache
        recognize = { _, image in try await ScreenVisionFallback.recognize(image) }
        thumbnail = Self.proxyImage
    }

    public func analyze(
        fileURLs: [URL], work: ProcessingLane = .standalone(), useContextualNaming: Bool = true, useFoundationModels: Bool = true,
        preparedRecognition: PreparedRecognition? = nil, diagnostics: DiagnosticOperationHandle? = nil,
        onProgress: @Sendable (Double, String) async throws -> Void = { _, _ in }
    ) async throws -> ScreenCatalog {
        try await withTaskCancellationHandler {
            do {
                let result = try await catalog(fileURLs: fileURLs, work: work, useContextualNaming: useContextualNaming,
                                               useFoundationModels: useFoundationModels,
                                               preparedRecognition: preparedRecognition, diagnostics: diagnostics, onProgress: onProgress)
                await preparedRecognition?.cancelAndDrain()
                try Task.checkCancellation()
                return result
            } catch {
                await preparedRecognition?.cancelAndDrain()
                throw error
            }
        } onCancel: { preparedRecognition?.cancel() }
    }

    private func catalog(
        fileURLs: [URL], work: ProcessingLane, useContextualNaming: Bool, useFoundationModels: Bool,
        preparedRecognition: PreparedRecognition?, diagnostics: DiagnosticOperationHandle?, onProgress: @Sendable (Double, String) async throws -> Void
    ) async throws -> ScreenCatalog {
        try Task.checkCancellation()
        await diagnostics?.stage(.cataloging)
        var fileDigests: [SHA256.Digest?] = []
        var firstDigest: SHA256.Digest?
        var digests: [SHA256.Digest] = []
        var firstByDigest: [SHA256.Digest: Int] = [:]
        var sources: [Int] = []
        var failures: Set<Int> = []
        for start in stride(from: 0, to: fileURLs.count, by: 16) {
            try Task.checkCancellation()
            let end = min(start + 16, fileURLs.count)
            let batchURLs = Array(fileURLs[start..<end])
            let batchDigests = try await work.perform {
                try batchURLs.map { url -> SHA256.Digest? in
                    try Task.checkCancellation()
                    return (try? Data(contentsOf: url)).map { SHA256.hash(data: $0) }
                }
            }
            for (offset, digest) in batchDigests.enumerated() {
                let index = start + offset
                if index == 0 { firstDigest = digest }
                if let digest { digests.append(digest) } else { failures.insert(index) }
                let source = digest.flatMap { firstByDigest[$0] } ?? index
                fileDigests.append(digest)
                sources.append(source)
                if let digest, source == index { firstByDigest[digest] = index }
            }
        }
        let matchesPrevious = digests.count == fileURLs.count && digests == previousDigests
            && useContextualNaming == previousContextualNaming
            && useFoundationModels == previousFoundationModels
        let cached = matchesPrevious && previousCatalog?.recognitionFailures == 0 && previousCatalog?.errorDescription == nil
        let needsPrepared = useContextualNaming && !cached && firstDigest.map { completeEvidence[$0] == nil } == true
        let preparedTask = try await preparedRecognition?.task(matching: needsPrepared ? firstDigest : nil)
        if cached, let previousCatalog {
            try await onProgress(1, String(localized: "Results reused", bundle: .module))
            return previousCatalog
        }
        var savedSources = sources
        var savedNames: [Int: ScreenNameResult] = [:]
        var labels = sources.map { ScreenClassification(screenID: $0 + 1, name: String(localized: "Screenshot to Review", bundle: .module)) }
        var contextual = false
        var visionNames = 0
        var errorDescription: String?
        if useContextualNaming {
            var stateSources = sources
            var recognition: [Int: ScreenVisionFallback.Recognition] = [:]
            let pendingOCR = fileURLs.indices.filter { sources[$0] == $0 }
            let sharedEvidence = await recognitionCache.values(for: fileDigests.compactMap { $0 })
            let recognitionOperation = recognitionOperation
            let recognitionCache = recognitionCache
            let cachedEvidence = completeEvidence
            let fileDigests = fileDigests
            let recognize = recognize
            let thumbnail = thumbnail
            // Prepared OCR owns its lane already; finish other evidence before waiting for it.
            let readingOrder = preparedTask == nil ? pendingOCR : pendingOCR.filter { $0 != 0 } + pendingOCR.filter { $0 == 0 }
            await diagnostics?.stage(.recognition)
            // Skip ProcessingLane cooldowns for in-memory cache hits; only uncached extractions acquire the lane.
            var cachedReadings: [(Int, Evidence?)] = []
            var uncachedOrder: [Int] = []
            for index in readingOrder {
                if let digest = fileDigests[index], let evidence = cachedEvidence[digest] ?? sharedEvidence[digest] {
                    if cachedEvidence[digest] == nil { remember(evidence, for: digest) }
                    cachedReadings.append((index, evidence))
                } else {
                    uncachedOrder.append(index)
                }
            }
            // Only prewarm while Vision OCR is actually running; otherwise prewarm queues in front of the first real request.
            if useFoundationModels, !uncachedOrder.isEmpty { ScreenSemanticNamer.prewarm() }
            let cachedCount = cachedReadings.count
            if cachedCount > 0 {
                try await onProgress(Double(cachedCount) / Double(max(1, pendingOCR.count)) * 0.1, String(localized: "Reading screens with Vision", bundle: .module))
            }
            let extractOne: @Sendable (Int) async throws -> (Int, Evidence?) = { index in
                do {
                    let evidence: Evidence
                    if index == 0, let preparedTask { evidence = try await preparedTask.value }
                    else {
                        let data = try Data(contentsOf: fileURLs[index])
                        guard SHA256.hash(data: data) == fileDigests[index] else { throw CocoaError(.fileReadUnknown) }
                        let recognition: Recognition = { data, image in
                            if let recognitionOperation { return try await recognitionOperation(fileURLs[index]) }
                            return try await recognize(data, image)
                        }
                        evidence = try await Self.extractEvidence(data, thumbnail: thumbnail, recognize: recognition)
                    }
                    try Task.checkCancellation()
                    if let digest = fileDigests[index] {
                        await self.remember(evidence, for: digest)
                        if evidence.recognition != nil {
                            await recognitionCache.insert(evidence, for: digest)
                        }
                    }
                    return (index, evidence)
                }
                catch is CancellationError { throw CancellationError() }
                catch {
                    await diagnostics?.issue(.classify(error), at: .recognition)
                    return (index, nil)
                }
            }
            // Keep 2 workers busy. VisionConcurrencyGate also counts prepared OCR, so extractions never exceed 2 in total.
            // Process in chunks of 8 inside work.perform to avoid paying a ProcessingLane cooldown on every single image.
            var uncachedReadings: [(Int, Evidence?)] = []
            uncachedReadings.reserveCapacity(uncachedOrder.count)
            let workerLimit = 2
            for start in stride(from: 0, to: uncachedOrder.count, by: 8) {
                try Task.checkCancellation()
                let chunk = Array(uncachedOrder[start..<min(start + 8, uncachedOrder.count)])
                let chunkResults = try await work.perform {
                    if chunk.count <= 1 {
                        var out: [(Int, Evidence?)] = []
                        out.reserveCapacity(chunk.count)
                        for index in chunk {
                            try Task.checkCancellation()
                            out.append(try await extractOne(index))
                        }
                        return out
                    }
                    return try await withThrowingTaskGroup(of: (Int, Evidence?).self) { group in
                        var next = 0
                        for _ in 0..<min(workerLimit, chunk.count) {
                            let idx = chunk[next]; next += 1
                            group.addTask { try await extractOne(idx) }
                        }
                        var out: [(Int, Evidence?)] = []
                        out.reserveCapacity(chunk.count)
                        while let result = try await group.next() {
                            out.append(result)
                            if next < chunk.count {
                                let idx = chunk[next]; next += 1
                                group.addTask { try await extractOne(idx) }
                            }
                        }
                        return out
                    }
                }
                uncachedReadings.append(contentsOf: chunkResults)
                try await onProgress(Double(cachedCount + uncachedReadings.count) / Double(max(1, pendingOCR.count)) * 0.1, String(localized: "Reading screens with Vision", bundle: .module))
            }
            let readings = cachedReadings + uncachedReadings
            var samples = [[UInt8]?](repeating: nil, count: fileURLs.count)
            for (index, evidence) in readings {
                if let failure = evidence?.recognitionFailure { await diagnostics?.issue(failure, at: .recognition) }
                samples[index] = evidence?.comparisonPixels
                recognition[index] = evidence?.recognition
            }
            await diagnostics?.stage(.comparison)
            let comparisonStart = ContinuousClock.now
            executedComparisons = 0
            executedComparisonTime = .zero
            let digests = digests
            let frozenSamples = samples
            let frozenRecognition = recognition
            var visionResolved = 0
            var modelComparisons = 0
            var unresolved: [String: Int] = [:]
            var representatives: [Int] = []
            let grayscaleImages = Dictionary(readings.compactMap { index, evidence in
                evidence?.grayscale.map { (index, $0) }
            }, uniquingKeysWith: { first, _ in first })
            let grayscale: @Sendable (Int) throws -> Grayscale = { index in
                try grayscaleImages[index]?.image() ?? Self.grayscale(fileURLs[index])
            }
            // Nearest earlier representatives in distance order. `visionSame` means local evidence already proved the state.
            let candidates: @Sendable (Int, [Int]) async throws -> (ordered: [(candidate: Int, visionSame: Bool)], resolved: Int, reasons: [String]) = { index, known in
                guard !known.isEmpty else { return ([], 0, []) }
                let currentPixels = frozenSamples[index]
                let currentRecognition = frozenRecognition[index]
                let useModel = useFoundationModels && ScreenSemanticNamer.isAvailable
                return try await work.perform {
                    var distances: [(Int, Double)] = []
                    distances.reserveCapacity(min(known.count, 16))
                    for previous in known {
                        try Task.checkCancellation()
                        guard let distance = Self.candidateDistance(pixels: currentPixels, otherPixels: frozenSamples[previous]) else { continue }
                        if let currentRecognition, let other = frozenRecognition[previous], currentRecognition.clearlyDiffers(from: other) { continue }
                        distances.append((previous, distance))
                    }
                    let threeNearestRepresentatives = distances.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }.prefix(3)
                    var ordered: [(candidate: Int, visionSame: Bool)] = []
                    var resolved = 0
                    var reasons: [String] = []
                    for (previous, _) in threeNearestRepresentatives {
                        try Task.checkCancellation()
                        if let current = currentRecognition, let other = frozenRecognition[previous] {
                            if let same = current.sameState(as: other) {
                                resolved += 1
                                if same { ordered.append((previous, true)); break }
                                continue
                            }
                            reasons.append(current.ambiguity(with: other))
                            // Unproven is a distinct state, except a near miss: the same page whose animated chrome defeats pixels and OCR.
                            // Same header, same text at the same places and pixels that differ only by a few pixels of scroll.
                            if current.hasComparableTitle(with: other), current.hasSameContentText(as: other) {
                                try Task.checkCancellation()
                                let microScrolled: Bool
                                do {
                                    microScrolled = try Self.sameAfterMicroScroll(grayscale(index), grayscale(previous))
                                } catch is CancellationError {
                                    throw CancellationError()
                                } catch {
                                    microScrolled = false
                                }
                                if microScrolled {
                                    resolved += 1
                                    ordered.append((previous, true))
                                    break
                                }
                            }
                            if current.isNearMiss(of: other), useModel {
                                ordered.append((previous, false))
                            }
                            continue
                        }
                        // Without Vision evidence the model is the only judge left.
                        reasons.append("noRecognition")
                        if useModel { ordered.append((previous, false)) }
                    }
                    return (ordered, resolved, reasons)
                }
            }
            let nonDuplicates = fileURLs.indices.filter { sources[$0] == $0 }
            for index in fileURLs.indices {
                try Task.checkCancellation()
                if sources[index] != index {
                    stateSources[index] = stateSources[sources[index]]
                    continue
                }
                let found = try await candidates(index, representatives)
                visionResolved += found.resolved
                for reason in found.reasons { unresolved[reason, default: 0] += 1 }
                let ordered = found.ordered
                // The model runs out of process, so it does not hold a lane or pay its cooldown.
                let compareWithModel: @Sendable (Int) async throws -> (Int, Result<Bool, Error>) = { previous in
                    do {
                        let compare: @Sendable () async throws -> Bool = {
                            try await ScreenSemanticNamer.sameContent(fileURLs[previous], fileURLs[index])
                        }
                        let same = digests.count == fileURLs.count
                            ? try await self.cachedComparison(Set([digests[previous], digests[index]]), operation: compare)
                            : try await compare()
                        return (previous, .success(same))
                    } catch is CancellationError { throw CancellationError() }
                    catch { return (previous, .failure(error)) }
                }
                let modelCandidates = ordered.filter { !$0.visionSame }.map(\.candidate)
                var verdicts: [Int: Result<Bool, Error>] = [:]
                // The nearest candidate usually decides. Only when it fails to match are the rest asked together.
                if let nearest = modelCandidates.first {
                    modelComparisons += 1
                    let (_, verdict) = try await compareWithModel(nearest)
                    verdicts[nearest] = verdict
                    let rest = Array(modelCandidates.dropFirst())
                    if case .success(true) = verdict {} else if !rest.isEmpty {
                        modelComparisons += rest.count
                        try await withThrowingTaskGroup(of: (Int, Result<Bool, Error>).self) { group in
                            for previous in rest { group.addTask { try await compareWithModel(previous) } }
                            for try await (previous, verdict) in group { verdicts[previous] = verdict }
                        }
                    }
                }
                for case .failure(let error) in verdicts.values {
                    Logger(subsystem: "com.qeude.stillset", category: "ImageAnalysis").error("Image comparison failed")
                    await diagnostics?.issue(.classify(error), at: .comparison)
                    errorDescription = String(localized: "Apple Intelligence: \(error.localizedDescription)", bundle: .module)
                }
                if let match = ordered.first(where: { entry in
                    if entry.visionSame { return true }
                    if case .success(true)? = verdicts[entry.candidate] { return true }
                    return false
                }) { stateSources[index] = match.candidate }
                if stateSources[index] == index { representatives.append(index) }
                try await onProgress(Double(index + 1) / Double(fileURLs.count) * 0.3 + 0.1,
                                 String(localized: "Grouping states: \(index + 1) of \(fileURLs.count)", bundle: .module))
            }
            savedSources = stateSources
            // Counts only: screen content never reaches the log.
            let confidence = Dictionary(grouping: nonDuplicates) { index -> String in
                guard let recognition = frozenRecognition[index], recognition.title != nil else { return "none" }
                switch recognition.titleConfidence {
                case ..<0.5: return "lt50"
                case ..<0.7: return "lt70"
                case ..<0.85: return "lt85"
                default: return "ge85"
                }
            }.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value.count)" }.joined(separator: ",")
            let executed = (executedComparisons, executedComparisonTime)
            Logger(subsystem: "com.qeude.stillset", category: "Timing").info(
                "comparison executed=\(executed.0, privacy: .public) executedSeconds=\(executed.1.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2))), privacy: .public) titleConfidence=\(confidence, privacy: .public) states=\(representatives.count, privacy: .public) visionResolved=\(visionResolved, privacy: .public) unresolved=\(unresolved.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ","), privacy: .public) modelComparisons=\(modelComparisons, privacy: .public) seconds=\(comparisonStart.duration(to: .now).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2))), privacy: .public)")
            let names = try await ScreenSemanticNamer.classify(
                fileURLs: fileURLs, sources: stateSources, work: work, cachedNames: matchesPrevious && stateSources == previousSources ? previousNames : [:],
                recognition: recognition, useFoundationModels: useFoundationModels, diagnostics: diagnostics
            ) { fraction, detail in
                try await onProgress(0.4 + fraction * 0.6, detail)
            }
            contextual = names.allSatisfy { $0.error == nil && !$0.usedVision }
            visionNames = names.filter(\.usedVision).count
            var knownKeys: [String: (id: Int, canonicalName: String)] = [:]
            var nextScreenID = 1
            for index in fileURLs.indices {
                try Task.checkCancellation()
                let source = stateSources[index]
                if source != index {
                    labels[index] = labels[source]
                } else {
                    let rawName = names[index].name
                    if names[index].error == nil { savedNames[index] = names[index] }
                    let key = Self.canonicalGroupKey(rawName)
                    let group: (id: Int, canonicalName: String)
                    if let existing = knownKeys[key] {
                        group = existing
                    } else {
                        group = (nextScreenID, rawName)
                        knownKeys[key] = group
                        nextScreenID += 1
                    }
                    labels[index] = ScreenClassification(screenID: group.id, name: group.canonicalName, stateID: source + 1)
                }
                if let error = names[index].error {
                    failures.insert(index)
                    errorDescription = error
                }
            }
        }
        try Task.checkCancellation()
        let catalog = ScreenCatalog(classifications: labels, usedContextualNaming: contextual,
                                    visionNames: visionNames, recognitionFailures: failures.count, errorDescription: errorDescription)
        if digests.count == fileURLs.count {
            previousDigests = digests
            previousCatalog = catalog
            previousContextualNaming = useContextualNaming
            previousFoundationModels = useFoundationModels
            previousSources = savedSources
            previousNames = savedNames
        }
        try await onProgress(1, String(localized: "Screenshots ready", bundle: .module))
        try Task.checkCancellation()
        return catalog
    }

    private func remember(_ evidence: Evidence, for digest: SHA256.Digest) {
        if evidence.recognition != nil { completeEvidence[digest] = evidence }
    }

    private var executedComparisons = 0
    private var executedComparisonTime = Duration.zero

    func cachedComparison(
        _ pair: Set<SHA256.Digest>, operation: @Sendable () async throws -> Bool
    ) async throws -> Bool {
        try Task.checkCancellation()
        if let result = comparisons[pair] { return result }
        let start = ContinuousClock.now
        let result = try await operation()
        executedComparisons += 1
        executedComparisonTime += start.duration(to: .now)
        try Task.checkCancellation()
        // ponytail: bounded session cache; evict the whole cache if 512 distinct pairs are exceeded.
        if comparisons.count >= 512 { comparisons.removeAll(keepingCapacity: true) }
        comparisons[pair] = result
        return result
    }

    nonisolated static func orderedMap<Input: Sendable, Output: Sendable>(
        _ inputs: [Input], work: ProcessingLane = .standalone(),
        operation: @escaping @Sendable (Input) async throws -> Output,
        onProgress: @Sendable (Int) async throws -> Void = { _ in }
    ) async throws -> [Output] {
        var results: [Output] = []
        for input in inputs {
            let value = try await work.perform { try await operation(input) }
            results.append(value)
            try await onProgress(results.count)
            try Task.checkCancellation()
        }
        return results
    }

    nonisolated static func canonicalGroupKey(_ name: String) -> String {
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let cleaned = folded.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        return cleaned.isEmpty ? folded.trimmingCharacters(in: .whitespacesAndNewlines) : cleaned
    }

    nonisolated static func candidateDistance(pixels: [UInt8]?, otherPixels: [UInt8]?) -> Double? {
        guard let pixels, let otherPixels, !pixels.isEmpty, pixels.count == otherPixels.count else { return nil }
        let total = pixels.withUnsafeBufferPointer { p in
            otherPixels.withUnsafeBufferPointer { q in
                var sum = 0
                for i in 0..<p.count { sum += abs(Int(p[i]) - Int(q[i])) }
                return sum
            }
        }
        let distance = Double(total) / Double(pixels.count)
        return distance <= 12 ? distance : nil
    }

    /// True when every horizontal strip of the content area matches the other image after a vertical offset of a few pixels.
    /// A settling scroll moves content but not fixed chrome, so each strip picks its own offset. Any change larger than a block fails.
    nonisolated static func sameAfterMicroScroll(_ first: URL, _ second: URL) throws -> Bool {
        try sameAfterMicroScroll(grayscale(first), grayscale(second))
    }

    typealias Grayscale = (pixels: [UInt8], width: Int, height: Int)

    /// Every distinct capture keeps one of these until its recording is closed, so the pixels are stored compressed.
    struct CompressedGrayscale: Sendable {
        let data: Data
        let width: Int
        let height: Int

        init(_ image: Grayscale) throws {
            data = try (Data(image.pixels) as NSData).compressed(using: .lz4) as Data
            width = image.width
            height = image.height
        }

        func image() throws -> Grayscale {
            let pixels = [UInt8](try (data as NSData).decompressed(using: .lz4) as Data)
            guard pixels.count == width * height else { throw CocoaError(.coderInvalidValue) }
            return (pixels, width, height)
        }
    }

    nonisolated static func sameAfterMicroScroll(_ a: Grayscale, _ b: Grayscale) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
        let width = a.width, height = a.height
        let strip = 64, reach = 8, margin = 8, block = 16
        // The top holds the status bar and the bottom the tab bar and mini player, which animate on their own.
        let top = Int(Double(height) * 0.06), bottom = Int(Double(height) * 0.82)
        // A sticky navigation bar sits in the upper 20%; blocks there may remain fixed (shift = 0) while content below scrolls.
        let stickyHeaderBottom = Int(Double(height) * 0.20)
        guard bottom - top >= strip * 4, width > margin * 2 + block else { return false }
        return a.pixels.withUnsafeBufferPointer { p in
            b.pixels.withUnsafeBufferPointer { q in
                let maxBlockSum = 24 * block * block
                for y in stride(from: top, to: bottom - strip, by: strip) {
                    var bestShift = 0, bestTotal = Int.max
                    for shift in -reach...reach where y + shift >= 0 && y + shift + strip <= height {
                        var total = 0
                        for row in stride(from: 0, to: strip, by: 2) {
                            let ra = (y + row) * width, rb = (y + shift + row) * width
                            for x in stride(from: margin, to: width - margin, by: 2) { total += abs(Int(p[ra + x]) - Int(q[rb + x])) }
                        }
                        if total < bestTotal { bestTotal = total; bestShift = shift }
                    }
                    for bx in stride(from: margin, to: width - margin - block, by: block) {
                        for by in stride(from: 0, through: strip - block, by: block) {
                            var sum = 0
                            for row in by..<(by + block) {
                                let ra = (y + row) * width, rb = (y + bestShift + row) * width
                                for x in bx..<(bx + block) { sum += abs(Int(p[ra + x]) - Int(q[rb + x])) }
                            }
                            if sum > maxBlockSum {
                                // Allow fixed sticky-header blocks in the upper 20% to match at zero shift.
                                if bestShift != 0 && y + by < stickyHeaderBottom {
                                    var zeroSum = 0
                                    for row in by..<(by + block) {
                                        let ra = (y + row) * width
                                        for x in bx..<(bx + block) { zeroSum += abs(Int(p[ra + x]) - Int(q[ra + x])) }
                                    }
                                    if zeroSum <= maxBlockSum { continue }
                                }
                                return false
                            }
                        }
                    }
                }
                return true
            }
        }
    }

    private nonisolated static func grayscale(_ url: URL) throws -> Grayscale {
        // Bounded to 800px so high-DPI phone screenshots match fast (~14x fewer pixels than 3000px) while keeping 400x800 fixtures exact.
        try grayscale(proxyImage(url))
    }

    private nonisolated static func grayscale(_ image: CGImage) throws -> Grayscale {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else {
                throw CocoaError(.coderInvalidValue)
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return (pixels, width, height)
    }

    nonisolated static func comparisonPixels(_ url: URL) throws -> [UInt8] {
        try comparisonPixels(Data(contentsOf: url))
    }

    nonisolated static func comparisonPixels(_ data: Data) throws -> [UInt8] {
        try comparisonPixels(proxyImage(data))
    }

    nonisolated static func comparisonPixels(_ image: CGImage) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: 32 * 64)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 32, height: 64,
                                          bitsPerComponent: 8, bytesPerRow: 32,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else {
                throw CocoaError(.coderInvalidValue)
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 64))
        }
        return pixels
    }

    nonisolated static func proxyImage(_ url: URL) throws -> CGImage {
        try proxyImage(Data(contentsOf: url))
    }

    nonisolated static func proxyImage(_ data: Data) throws -> CGImage {
        try boundedImage(data)
    }

    nonisolated static func modelImage(_ url: URL) throws -> CGImage {
        try boundedImage(Data(contentsOf: url), maxPixelSize: 768)
    }

    /// Without a size, the image is large enough to read: 800 pixels for a phone, and more for a window, whose text is smaller.
    nonisolated static func boundedImage(_ data: Data, maxPixelSize: Int? = nil) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw CocoaError(.fileReadCorruptFile) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let isWide = (properties?[kCGImagePropertyPixelWidth] as? Int ?? 0) > (properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let maxPixelSize = maxPixelSize ?? (isWide ? 1000 : 800)
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }

}
