import Foundation

/// Finds small changes that last, such as a switch, a checkmark or an error message, inside a pause that
/// `MotionAnalyzer` sees as still. The screen is divided into cells of 8 proxy pixels, compared with the frame
/// that represents the current state.
struct LocalChangeTracker: Sendable {
    enum Verdict: Sendable, Equatable {
        /// The frame shows the current state.
        case same
        /// Something differs but still moves, or has not lasted long enough.
        case changing
        /// Something differs and has been still for `quiet` seconds.
        case changed(quiet: TimeInterval)
    }

    static let cell = 8
    static func cells(_ length: Int) -> Int { (length + cell - 1) / cell }

    /// Typing leaves shorter gaps than this between two letters.
    static let settleDuration: TimeInterval = 0.35
    /// A cell that keeps moving for this long shows an animation or a video.
    private static let animationDuration: TimeInterval = 1
    /// A transition makes at least a quarter of its change within 100 ms. A glow or a progress bar creeps.
    private static let suddenShare = 4
    /// A cell that keeps changing at short intervals shows a timer or a counter: it is ignored until it rests.
    private static let tickWindow: TimeInterval = 4
    private static let tickRest: TimeInterval = 2
    private static let maximumTicks = 3
    /// A pointer slows down, so it may enter its last cell this long after it left the others. It must be shorter than
    /// `settleDuration`, or a click where the pointer rests would look like its arrival.
    private static let pointerSlowdown: TimeInterval = 0.3
    /// Two pointers in a recording of a small window.
    private static let maximumPointerCells = 12

    private struct Cell: Sendable {
        var lastMotion = -TimeInterval.infinity
        var motionStart = -TimeInterval.infinity
        /// Since the reference.
        var strongestMotion: UInt16 = 0
        /// Starts of the latest movements, oldest first.
        var ticks: [TimeInterval] = []
    }

    private var cells: [Cell] = []
    private var columns = 0
    private var rows = 0
    private var reference: Frame?

    var hasReference: Bool { reference != nil }

    /// Forgets the current state, but not which cells tick.
    mutating func endState() { reference = nil }

    mutating func setReference(_ frame: Frame) {
        var frame = frame
        frame.original = nil
        reference = frame
        for index in cells.indices { cells[index].strongestMotion = 0 }
    }

    /// Records what moved since `earlier`, a frame about 100 ms older.
    mutating func observe(_ frame: Frame, earlier: Frame?) {
        let columns = Self.cells(frame.width), rows = Self.cells(frame.height)
        if columns != self.columns || rows != self.rows {
            (self.columns, self.rows) = (columns, rows)
            cells = [Cell](repeating: Cell(), count: columns * rows)
            reference = nil
        }
        guard let earlier, let moved = Self.differences(frame, earlier, minimum: Self.minimumMotion) else { return }
        let time = frame.timestamp
        for (index, strength) in moved {
            cells[index].strongestMotion = max(cells[index].strongestMotion, strength)
            if time - cells[index].lastMotion >= Self.settleDuration {
                cells[index].motionStart = time
                cells[index].ticks.removeAll { time - $0 > Self.tickWindow }
                cells[index].ticks.append(time)
            }
            cells[index].lastMotion = time
        }
    }

    /// True when nothing moved lately, animations aside.
    func isQuiet(at time: TimeInterval, for duration: TimeInterval) -> Bool {
        cells.indices.allSatisfy { time - cells[$0].lastMotion >= duration || isAnimated($0) }
    }

    /// True when nothing crept away since `earlier`, animations aside.
    func isStill(_ frame: Frame, since earlier: Frame) -> Bool {
        (Self.differences(frame, earlier, minimum: Self.minimumMotion) ?? []).allSatisfy {
            isAnimated($0.cell, at: frame.timestamp) || isTicking($0.cell, at: frame.timestamp)
        }
    }

    func compare(_ frame: Frame) -> Verdict {
        guard let reference, let different = Self.differences(frame, reference) else { return .same }
        let time = frame.timestamp
        let changed = different.filter { index, strength in
            Int(cells[index].strongestMotion) * Self.suddenShare >= Int(strength) && !isAnimated(index, at: time) && !isTicking(index, at: time)
        }.map(\.cell)
        guard let quiet = changed.map({ time - cells[$0].lastMotion }).min() else { return .same }
        if isPointer(changed, different: different.map(\.cell)) { return .same }
        return quiet > 0 ? .changed(quiet: quiet) : .changing
    }

    /// True when only the mouse pointer moved: it left one place, covers another, and crossed cells that look as before.
    /// What it clicked shows as a third place, or changes while the pointer rests. Phones have no pointer, and there
    /// a key or a row that lights up under the finger would look like one.
    private func isPointer(_ changed: [Int], different: [Int]) -> Bool {
        // The place it left may tick, after the pointer came, clicked and went.
        guard columns > rows, [changed, different].contains(where: { Self.areTwoPointers($0, columns: columns) }),
              let start = changed.map({ cells[$0].motionStart }).max() else { return false }
        let known = Set(different)
        return cells.indices.contains { cells[$0].lastMotion >= start - Self.pointerSlowdown && !known.contains($0) && !isAnimated($0) }
    }

    /// True when these cells form exactly two places of a few cells.
    static func areTwoPointers(_ cells: [Int], columns: Int) -> Bool {
        guard cells.count <= maximumPointerCells else { return false }
        var remaining = Set(cells), places = 0
        while let first = remaining.popFirst() {
            places += 1
            var queue = [first]
            while let cell = queue.popLast() {
                for other in remaining where abs(other % columns - cell % columns) <= 1 && abs(other / columns - cell / columns) <= 1 {
                    remaining.remove(other)
                    queue.append(other)
                }
            }
        }
        return places == 2
    }

    private func isAnimated(_ index: Int) -> Bool { cells[index].lastMotion - cells[index].motionStart >= Self.animationDuration }

    private func isAnimated(_ index: Int, at time: TimeInterval) -> Bool {
        isAnimated(index) && time - cells[index].lastMotion < Self.settleDuration
    }

    /// The other digits of a timer change less often than the last one, so its neighbors count too.
    private func isTicking(_ index: Int, at time: TimeInterval) -> Bool {
        neighbors(index).contains {
            time - cells[$0].lastMotion < Self.tickRest && cells[$0].ticks.count >= Self.maximumTicks
        }
    }

    private func neighbors(_ index: Int) -> [Int] {
        let x = index % columns, y = index / columns
        return (max(0, y - 1)...min(rows - 1, y + 1)).flatMap { row in
            (max(0, x - 1)...min(columns - 1, x + 1)).map { row * columns + $0 }
        }
    }

    /// Cells with a visible difference. The status bar is ignored, and so is anything under three pixels wide:
    /// text cursors, scroll bars and the edge of a progress bar.
    static func differences(_ a: Frame, _ b: Frame, minimum: UInt16 = minimumChange) -> [(cell: Int, strength: UInt16)]? {
        guard a.width == b.width, a.height == b.height, a.luma.count == a.width * a.height, b.luma.count == a.luma.count,
              a.width > 0, a.height > 0 else { return nil }
        let width = a.width, height = a.height
        let columns = cells(width)
        let top = Int((Double(height) * (height > width ? 0.06 : 0.035)).rounded(.up))
        var result: [(cell: Int, strength: UInt16)] = []
        var sums = [UInt16](repeating: 0, count: width)
        var strong: [Int] = []
        a.luma.withUnsafeBytes { p in
            b.luma.withUnsafeBytes { q in
                for row in 0..<cells(height) {
                    let lines = max(top, row * cell)..<max(top, min(height, (row + 1) * cell))
                    guard !lines.isEmpty else { continue }
                    let strongest = LumaKernels.columnDifferences(p.baseAddress!, q.baseAddress!, width: width, rows: lines, into: &sums)
                    guard strongest >= minimum else { continue }
                    strong.removeAll(keepingCapacity: true)
                    for x in 0..<width where sums[x] >= minimum { strong.append(x) }
                    // The columns need not touch: the dots of a password do not.
                    for index in strong.indices where index + 2 < strong.count && strong[index + 2] - strong[index] < cell {
                        for x in strong[index...(index + 2)] {
                            let changed = row * columns + x / cell
                            if result.last.map({ $0.cell < changed }) ?? true { result.append((changed, sums[x])) }
                            else if let known = result.lastIndex(where: { $0.cell == changed }) { result[known].strength = max(result[known].strength, sums[x]) }
                        }
                    }
                }
            }
        }
        // A color can change without its brightness: a gray heart that turns red.
        if let p = a.chroma, let q = b.chroma, p.count == q.count, p.count == columns * cells(height) * 2 {
            let known = Set(result.map(\.cell)), minimumColor = Int(minimum) / 5
            for index in (top / cell * columns)..<(p.count / 2) where !known.contains(index) {
                let difference = max(abs(Int(p[index * 2]) - Int(q[index * 2])), abs(Int(p[index * 2 + 1]) - Int(q[index * 2 + 1])))
                if difference >= minimumColor { result.append((index, UInt16(difference * 5))) }
            }
        }
        return result
    }

    /// Sums over the 8 pixels of a cell's column. Compression noise stays below, and a light gray selection above.
    static let minimumChange: UInt16 = 64
    /// Lower, so that a slow animation does not look still.
    private static let minimumMotion: UInt16 = 40
}
