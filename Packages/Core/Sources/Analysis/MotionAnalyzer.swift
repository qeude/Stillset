import Foundation

public struct MotionAnalyzer: Sendable {
    private let gridSize = 6
    private let activeRegionThreshold: Float = 0.012
    private var persistentMotionSeconds = [TimeInterval](repeating: 0, count: 36)
    private var dynamicRegions = Set<Int>()
    /// How long each region has been still. An animation is over after `animationRest`.
    private var restSeconds = [TimeInterval](repeating: 0, count: 36)
    private let animationRest: TimeInterval = 1.5
    private let pulseRest: TimeInterval = 0.5
    private var previousTimestamp: TimeInterval?

    public init() {}

    public mutating func sample(current: Frame, previous: Frame?) -> MotionSample {
        guard let previous,
              current.width == previous.width,
              current.height == previous.height,
              current.luma.count == previous.luma.count,
              current.luma.count == current.width * current.height,
              current.width > 0,
              current.height > 0 else {
            previousTimestamp = current.timestamp
            return MotionSample(timestamp: current.timestamp, globalEnergy: 0, movingAreaRatio: 0, regionalEnergy: [])
        }

        let width = current.width
        let height = current.height
        var energy = [Float](repeating: 0, count: gridSize * gridSize)
        var pixelCounts = [Int](repeating: 0, count: energy.count)
        let delta = max(0, current.timestamp - (previousTimestamp ?? previous.timestamp))

        previous.luma.withUnsafeBytes { previousBytes in
            current.luma.withUnsafeBytes { currentBytes in
                guard let before = previousBytes.bindMemory(to: UInt8.self).baseAddress,
                      let after = currentBytes.bindMemory(to: UInt8.self).baseAddress else { return }

                for regionY in 0..<gridSize {
                    let minY = (regionY * height + gridSize - 1) / gridSize
                    let maxY = ((regionY + 1) * height + gridSize - 1) / gridSize
                    for regionX in 0..<gridSize {
                        let minX = (regionX * width + gridSize - 1) / gridSize
                        let maxX = ((regionX + 1) * width + gridSize - 1) / gridSize
                        let region = regionY * gridSize + regionX
                        pixelCounts[region] = (maxX - minX) * (maxY - minY)

                        energy[region] = Float(LumaKernels.absoluteDifference(before, after, width: width, x: minX..<maxX, y: minY..<maxY))
                    }
                }
            }
        }

        var regionalEnergy = [Float](repeating: 0, count: energy.count)
        var rawMovingCount = 0
        for index in energy.indices {
            guard pixelCounts[index] > 0 else { continue }
            let normalizedEnergy = energy[index] / Float(pixelCounts[index] * 255)
            regionalEnergy[index] = normalizedEnergy
            if normalizedEnergy >= activeRegionThreshold { rawMovingCount += 1 }
        }
        let rawMovingArea = Float(rawMovingCount) / Float(regionalEnergy.count)

        for index in restSeconds.indices {
            restSeconds[index] = regionalEnergy[index] >= activeRegionThreshold ? 0 : restSeconds[index] + delta
            // A pulse rests briefly between two beats.
            if restSeconds[index] >= (dynamicRegions.contains(index) ? animationRest : pulseRest) {
                dynamicRegions.remove(index)
                persistentMotionSeconds[index] = 0
            }
        }

        // ponytail: ignore motion isolated to persistent regions; upgrade to a spatial mask when animated content spans more than half of the frame.
        // A video in the page may cover more than 30%. Scrolling moves regions over most of the height, a video does not.
        let movingRows = Set(regionalEnergy.indices.filter { regionalEnergy[$0] >= activeRegionThreshold }.map { $0 / gridSize })
        let isLargeVideo = rawMovingArea > 0.30 && rawMovingArea <= 0.50 && movingRows.count <= gridSize / 2
        if rawMovingArea <= 0.30 || isLargeVideo {
            for index in persistentMotionSeconds.indices {
                if regionalEnergy[index] >= activeRegionThreshold {
                    persistentMotionSeconds[index] += delta
                    if persistentMotionSeconds[index] >= (isLargeVideo ? 1.25 : 0.75) { dynamicRegions.insert(index) }
                }
            }
        }

        var effectiveMovingCount = 0
        var unmaskedDifference: Float = 0
        var unmaskedPixels = 0
        for index in energy.indices where !dynamicRegions.contains(index) {
            if regionalEnergy[index] >= activeRegionThreshold { effectiveMovingCount += 1 }
            unmaskedDifference += energy[index]
            unmaskedPixels += pixelCounts[index]
        }
        let movingAreaRatio = Float(effectiveMovingCount) / Float(regionalEnergy.count)
        let globalEnergy = unmaskedDifference / Float(max(1, unmaskedPixels) * 255)
        previousTimestamp = current.timestamp
        return MotionSample(timestamp: current.timestamp, globalEnergy: globalEnergy, movingAreaRatio: movingAreaRatio, regionalEnergy: regionalEnergy)
    }

    /// Measures the change since an earlier `anchor` frame without mutating dynamic-region state.
    /// Catches slow finger drags and spring-animation tails whose frame-to-frame delta stays below the per-frame threshold.
    public func drift(current: Frame, anchor: Frame) -> MotionSample {
        guard current.width == anchor.width,
              current.height == anchor.height,
              current.luma.count == anchor.luma.count,
              current.luma.count == current.width * current.height,
              current.width > 0,
              current.height > 0 else {
            return MotionSample(timestamp: current.timestamp, globalEnergy: 0, movingAreaRatio: 0, regionalEnergy: [])
        }
        let width = current.width
        let height = current.height
        var energy = [Float](repeating: 0, count: gridSize * gridSize)
        var pixelCounts = [Int](repeating: 0, count: energy.count)
        anchor.luma.withUnsafeBytes { anchorBytes in
            current.luma.withUnsafeBytes { currentBytes in
                guard let before = anchorBytes.bindMemory(to: UInt8.self).baseAddress,
                      let after = currentBytes.bindMemory(to: UInt8.self).baseAddress else { return }
                for regionY in 0..<gridSize {
                    let minY = (regionY * height + gridSize - 1) / gridSize
                    let maxY = ((regionY + 1) * height + gridSize - 1) / gridSize
                    for regionX in 0..<gridSize {
                        let minX = (regionX * width + gridSize - 1) / gridSize
                        let maxX = ((regionX + 1) * width + gridSize - 1) / gridSize
                        let region = regionY * gridSize + regionX
                        pixelCounts[region] = (maxX - minX) * (maxY - minY)
                        energy[region] = Float(LumaKernels.absoluteDifference(before, after, width: width, x: minX..<maxX, y: minY..<maxY))
                    }
                }
            }
        }
        let driftRegionThreshold: Float = 0.006
        var regionalEnergy = [Float](repeating: 0, count: energy.count)
        var effectiveMovingCount = 0
        var unmaskedDifference: Float = 0
        var unmaskedPixels = 0
        for index in energy.indices {
            guard pixelCounts[index] > 0 else { continue }
            let normalized = energy[index] / Float(pixelCounts[index] * 255)
            regionalEnergy[index] = normalized
            if !dynamicRegions.contains(index) {
                if normalized >= driftRegionThreshold { effectiveMovingCount += 1 }
                unmaskedDifference += energy[index]
                unmaskedPixels += pixelCounts[index]
            }
        }
        let movingAreaRatio = Float(effectiveMovingCount) / Float(regionalEnergy.count)
        let globalEnergy = unmaskedDifference / Float(max(1, unmaskedPixels) * 255)
        return MotionSample(timestamp: current.timestamp, globalEnergy: globalEnergy, movingAreaRatio: movingAreaRatio, regionalEnergy: regionalEnergy)
    }
}

public enum StabilityAnalyzer {
    public static func isMoving(_ sample: MotionSample) -> Bool {
        sample.movingAreaRatio >= 0.14 || sample.globalEnergy >= 0.10
    }

    /// Motion over a longer window. Movement within 30% of the screen is a localized animation, as in `MotionAnalyzer.sample`.
    public static func isSlowlyMoving(_ sample: MotionSample) -> Bool {
        sample.movingAreaRatio > 0.30 || sample.globalEnergy >= 0.015
    }
}
