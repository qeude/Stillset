/// Exact integer kernels for the per-frame measurements. They run for every frame of a recording.
enum LumaKernels {
    /// Sum of absolute differences over a rectangle of two images with the same width.
    static func absoluteDifference(
        _ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>, width: Int, x: Range<Int>, y: Range<Int>
    ) -> Int {
        var total = 0
        for row in y {
            let p = UnsafeRawPointer(a + row * width + x.lowerBound), q = UnsafeRawPointer(b + row * width + x.lowerBound)
            var offset = 0
            // Each lane adds at most 255 per step, so 256 steps fit in 16 bits.
            while x.count - offset >= 16 {
                var lanes = SIMD16<UInt16>.zero
                let end = min(offset + 256 * 16, offset + (x.count - offset) / 16 * 16)
                while offset < end {
                    let u = p.loadUnaligned(fromByteOffset: offset, as: SIMD16<UInt8>.self)
                    let v = q.loadUnaligned(fromByteOffset: offset, as: SIMD16<UInt8>.self)
                    lanes &+= SIMD16<UInt16>(truncatingIfNeeded: pointwiseMax(u, v) &- pointwiseMin(u, v))
                    offset += 16
                }
                total += Int(SIMD16<UInt32>(truncatingIfNeeded: lanes).wrappedSum())
            }
            while offset < x.count {
                total += abs(Int(p.load(fromByteOffset: offset, as: UInt8.self)) - Int(q.load(fromByteOffset: offset, as: UInt8.self)))
                offset += 1
            }
        }
        return total
    }

    /// Sum of absolute differences of each column over at most 256 rows. Returns the largest sum.
    static func columnDifferences(
        _ a: UnsafeRawPointer, _ b: UnsafeRawPointer, width: Int, rows: Range<Int>, into sums: inout [UInt16]
    ) -> UInt16 {
        sums.withUnsafeMutableBufferPointer { sums in
            var largest: UInt16 = 0, x = 0
            while x + 16 <= width {
                var lanes = SIMD16<UInt16>.zero
                for row in rows {
                    let u = a.loadUnaligned(fromByteOffset: row * width + x, as: SIMD16<UInt8>.self)
                    let v = b.loadUnaligned(fromByteOffset: row * width + x, as: SIMD16<UInt8>.self)
                    lanes &+= SIMD16<UInt16>(truncatingIfNeeded: pointwiseMax(u, v) &- pointwiseMin(u, v))
                }
                for lane in 0..<16 { sums[x + lane] = lanes[lane] }
                largest = max(largest, lanes.max())
                x += 16
            }
            while x < width {
                sums[x] = 0
                for row in rows {
                    let u = a.load(fromByteOffset: row * width + x, as: UInt8.self), v = b.load(fromByteOffset: row * width + x, as: UInt8.self)
                    sums[x] &+= UInt16(max(u, v) - min(u, v))
                }
                largest = max(largest, sums[x])
                x += 1
            }
            return largest
        }
    }

    /// Sum and squared sum of the 4-neighbor Laplacian over the interior pixels.
    static func laplacian(_ bytes: UnsafePointer<UInt8>, width: Int, height: Int) -> (sum: Int64, squared: Int64) {
        var sum: Int64 = 0, squared: Int64 = 0
        let raw = UnsafeRawPointer(bytes)
        for y in 1..<(height - 1) {
            let row = y * width
            var x = 1
            var rowSum = SIMD8<Int32>.zero, rowSquared = SIMD8<Int64>.zero
            while x + 8 <= width - 1 {
                func load(_ offset: Int) -> SIMD8<Int32> {
                    SIMD8<Int32>(truncatingIfNeeded: raw.loadUnaligned(fromByteOffset: row + x + offset, as: SIMD8<UInt8>.self))
                }
                let value = load(-1) &+ load(1) &+ load(-width) &+ load(width) &- (load(0) &<< 2)
                rowSum &+= value
                rowSquared &+= SIMD8<Int64>(truncatingIfNeeded: value &* value)
                x += 8
            }
            sum += Int64(rowSum.wrappedSum())
            squared += rowSquared.wrappedSum()
            while x < width - 1 {
                let i = row + x
                let value = Int64(bytes[i - 1]) + Int64(bytes[i + 1]) + Int64(bytes[i - width]) + Int64(bytes[i + width]) - 4 * Int64(bytes[i])
                sum += value
                squared += value * value
                x += 1
            }
        }
        return (sum, squared)
    }

    /// Maps full-range luma to video range with the decoder's own fixed-point rounding, into tightly packed rows.
    static func convertToVideoRange(
        _ source: UnsafePointer<UInt8>, rowBytes: Int, width: Int, height: Int, into destination: UnsafeMutablePointer<UInt8>
    ) {
        // 219 / 255 in 14 bits. The offset holds the lower bound of video range, 16, and the rounding.
        let offset: UInt32 = (16 << 14) + 8_000
        for y in 0..<height {
            let input = UnsafeRawPointer(source + y * rowBytes), output = UnsafeMutableRawPointer(destination + y * width)
            var x = 0
            while x + 16 <= width {
                let luma = SIMD16<UInt32>(truncatingIfNeeded: input.loadUnaligned(fromByteOffset: x, as: SIMD16<UInt8>.self))
                let mapped = (luma &* 14_018 &+ offset) &>> 14
                output.storeBytes(of: SIMD16<UInt8>(truncatingIfNeeded: mapped), toByteOffset: x, as: SIMD16<UInt8>.self)
                x += 16
            }
            while x < width {
                output.storeBytes(of: UInt8((UInt32(input.load(fromByteOffset: x, as: UInt8.self)) * 14_018 + offset) >> 14), toByteOffset: x, as: UInt8.self)
                x += 1
            }
        }
    }
}
