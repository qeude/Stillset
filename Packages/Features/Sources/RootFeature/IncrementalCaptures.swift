import Foundation
import StillsetCore

actor IncrementalCaptures {
    typealias Export = @Sendable ([UIState], URL, URL, Int, @escaping @Sendable (Int, URL) async -> Void) async throws -> [URL]

    private let videoURL: URL
    private let folderURL: URL
    private let preparedRecognition: ScreenCatalogAnalyzer.PreparedRecognition?
    private let onCapture: @Sendable (CapturedScreenshot) async -> Void
    private let export: Export
    private let work: ProcessingLane?
    private var pending: Task<Void, Error>?
    private var prefetchQueue: [URL] = []
    private var prefetchTasks: [UUID: Task<Void, Never>] = [:]
    private var acceptsStates = true
    private var acceptsPrefetch = true
    private var admittedCount = 0
    private var buffered: [UIState] = []
    private(set) var completed: [CapturedScreenshot] = []

    init(videoURL: URL, folderURL: URL, preparedRecognition: ScreenCatalogAnalyzer.PreparedRecognition?,
         work: ProcessingLane? = nil, export: @escaping Export = { states, video, folder, ordinal, callback in
             try await ScreenshotExporter.export(states: states, from: video, to: folder,
                                                 startingIndex: ordinal, onScreenshot: callback)
         }, onCapture: @escaping @Sendable (CapturedScreenshot) async -> Void) {
        self.videoURL = videoURL
        self.folderURL = folderURL
        self.preparedRecognition = preparedRecognition
        self.export = export
        self.work = work
        self.onCapture = onCapture
    }

    func append(_ states: [UIState]) async throws {
        try Task.checkCancellation()
        guard acceptsStates else { throw CancellationError() }
        for state in states {
            buffered.append(state)
            if pending == nil { startBufferedExport() }
            while buffered.count >= 4 {
                try await drain()
                try Task.checkCancellation()
                guard acceptsStates else { throw CancellationError() }
            }
        }
    }

    /// One export at a time takes everything buffered since the previous one started: at most four states.
    private func startBufferedExport() {
        let states = buffered
        buffered.removeAll(keepingCapacity: true)
        let ordinal = admittedCount
        admittedCount += states.count
        let export = export
        let work = work
        let videoURL = videoURL
        let folderURL = folderURL
        pending = Task {
            try Task.checkCancellation()
            let callback: @Sendable (Int, URL) async -> Void = { index, url in
                // Run prepared OCR on its own standalone lane so Vision/ANE cold-start never stalls VideoDecoder on the video's lane.
                if ordinal + index == 0 { self.preparedRecognition?.start(fileURL: url, work: .standalone()) }
                else if self.preparedRecognition != nil { await self.enqueuePrefetch(url) }
                await self.commit(CapturedScreenshot(state: states[index], fileURL: url))
            }
            if let work {
                _ = try await ScreenshotExporter.export(states: states, from: videoURL, to: folderURL,
                    startingIndex: ordinal, work: work, onScreenshot: callback)
            } else {
                _ = try await export(states, videoURL, folderURL, ordinal, callback)
            }
            try Task.checkCancellation()
            self.exportFinished()
        }
    }

    /// Runs inside the finished export, so whoever waits for that export already sees the next one.
    /// A failed export stays pending: the next drain reports its error.
    private func exportFinished() {
        pending = nil
        if !buffered.isEmpty { startBufferedExport() }
    }

    func finish() async throws -> [CapturedScreenshot] {
        acceptsStates = false
        while pending != nil {
            try await drain()
            try Task.checkCancellation()
        }
        // Stop queuing new prefetches and let any in-flight prefetch finish writing into ScreenRecognitionCache
        // before the catalog pass snapshots cached evidence (preventing duplicate OCR on the same files).
        acceptsPrefetch = false
        prefetchQueue.removeAll()
        let activePrefetches = Array(prefetchTasks.values)
        prefetchTasks.removeAll()
        try await withTaskCancellationHandler {
            for task in activePrefetches { _ = await task.value }
            try Task.checkCancellation()
        } onCancel: {
            for task in activePrefetches { task.cancel() }
        }
        return completed
    }

    func cancelAndDrain() async {
        acceptsStates = false
        acceptsPrefetch = false
        buffered.removeAll()
        prefetchQueue.removeAll()
        let pendingExport = pending
        pending = nil
        let activePrefetches = Array(prefetchTasks.values)
        prefetchTasks.removeAll()
        // Cancel both export and prefetch immediately so export cannot keep committing captures while prefetches unwind.
        pendingExport?.cancel()
        for task in activePrefetches { task.cancel() }
        if let pendingExport { _ = await pendingExport.result }
        for task in activePrefetches { _ = await task.value }
    }

    private func enqueuePrefetch(_ url: URL) {
        guard acceptsPrefetch else { return }
        prefetchQueue.append(url)
        startPrefetchWorkersIfNeeded()
    }

    private func startPrefetchWorkersIfNeeded() {
        // Run up to 2 concurrent Vision OCR prefetch workers while PNGs stream out (globally capped at 2 by VisionConcurrencyGate).
        while acceptsPrefetch, prefetchTasks.count < 2, !prefetchQueue.isEmpty {
            let id = UUID()
            prefetchTasks[id] = Task.detached(priority: .userInitiated) { [weak self] in
                while let self, let nextURL = await self.nextPrefetchURL() {
                    guard !Task.isCancelled else { break }
                    await ScreenCatalogAnalyzer.prefetchEvidence(fileURL: nextURL)
                }
                await self?.finishPrefetch(id)
            }
        }
    }

    private func nextPrefetchURL() -> URL? {
        guard acceptsPrefetch, !prefetchQueue.isEmpty else { return nil }
        return prefetchQueue.removeFirst()
    }

    private func finishPrefetch(_ id: UUID) {
        prefetchTasks.removeValue(forKey: id)
        startPrefetchWorkersIfNeeded()
    }

    private func drain() async throws {
        guard let pending else { return }
        try await withTaskCancellationHandler {
            try await pending.value
        } onCancel: { pending.cancel() }
    }

    private func commit(_ capture: CapturedScreenshot) async {
        completed.append(capture)
        await onCapture(capture)
    }
}
