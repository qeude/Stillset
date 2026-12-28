import Testing
@testable import StillsetCore

struct LumaKernelTests {
    /// Odd widths leave a scalar tail, and wide rows exceed one 16-bit accumulation.
    @Test(arguments: [(3, 3), (9, 5), (17, 4), (185, 400), (400, 279), (5000, 3)])
    func kernelsMatchTheScalarDefinition(width: Int, height: Int) {
        var generator = SystemRandomNumberGenerator()
        for extreme in [false, true] {
            let a = (0..<width * height).map { _ in extreme ? UInt8(0) : UInt8.random(in: 0...255, using: &generator) }
            let b = (0..<width * height).map { _ in extreme ? UInt8(255) : UInt8.random(in: 0...255, using: &generator) }
            let x = 1..<width, y = 1..<height
            var difference = 0
            for row in y { for column in x { difference += abs(Int(a[row * width + column]) - Int(b[row * width + column])) } }
            #expect(LumaKernels.absoluteDifference(a, b, width: width, x: x, y: y) == difference)
            var sum: Int64 = 0, squared: Int64 = 0
            for row in 1..<(height - 1) {
                for column in 1..<(width - 1) {
                    let i = row * width + column
                    let value = Int64(a[i - 1]) + Int64(a[i + 1]) + Int64(a[i - width]) + Int64(a[i + width]) - 4 * Int64(a[i])
                    sum += value
                    squared += value * value
                }
            }
            let laplacian = LumaKernels.laplacian(a, width: width, height: height)
            #expect(laplacian.sum == sum && laplacian.squared == squared)
        }
    }

    /// The table of the M6 media engine. Rounding differently would move the captures of full-range recordings.
    @Test func videoRangeConversionMatchesTheMediaEngine() {
        let width = 256 + 7
        let luma = (0..<width * 2).map { UInt8(truncatingIfNeeded: $0 % width) }
        var converted = [UInt8](repeating: 0, count: 256 * 2)
        LumaKernels.convertToVideoRange(luma, rowBytes: width, width: 256, height: 2, into: &converted)
        let known: [Int: UInt8] = [0: 16, 4: 19, 10: 25, 18: 31, 45: 54, 52: 60, 59: 66, 66: 72, 73: 78, 80: 84, 87: 90, 94: 96, 101: 102, 108: 108, 128: 126, 200: 187, 239: 220, 253: 232, 255: 234]
        for (input, output) in known { #expect(converted[input] == output && converted[256 + input] == output) }
        var tail = [UInt8](repeating: 0, count: 5)
        LumaKernels.convertToVideoRange(Array(luma[45..<50]), rowBytes: 5, width: 5, height: 1, into: &tail)
        #expect(tail == Array(converted[45..<50]))
    }
}
