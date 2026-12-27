/// Black bars around the picture, as fractions of the frame's width and height.
struct ContentInsets: Equatable, Sendable {
    var left = 0.0
    var top = 0.0
    var right = 0.0
    var bottom = 0.0

    static let none = Self()
}

/// Finds the black bars around a film from the brightest point on evenly spaced
/// rows and columns of each frame.
///
/// Bars have to match on opposite edges and hold still before they are cropped,
/// so a dark scene or a dark window does not move the sampling regions.
struct LetterboxDetector {
    /// Rows, and also columns, measured in each frame.
    static let lineCount = 180
    /// Encoded brightness. Compressed video rarely gives a perfect black.
    private static let blackLevel: Float = 0.05
    /// Wide enough for 4:3 on a 21:9 display.
    private static let largestBar = 45
    /// Allows for the strip beside the camera on a MacBook display.
    private static let largestDifference = 6
    private static let holdSeconds = 2.0

    /// Black lines at the start and end of one axis.
    private struct Bars: Equatable {
        var leading = 0
        var trailing = 0

        func isClose(to other: Self) -> Bool {
            abs(leading - other.leading) <= 1 && abs(trailing - other.trailing) <= 1
        }
    }

    private struct Axis {
        private(set) var applied = Bars()
        private var candidate = Bars()
        private var candidateSince = 0.0

        mutating func update(_ measured: Bars, timestamp: Double) {
            if measured.isClose(to: applied) {
                candidate = applied
            } else if measured.leading < applied.leading - 1 || measured.trailing < applied.trailing - 1 {
                // The picture now reaches into a cropped bar. Open up at once and
                // let the new shape prove itself.
                applied = Bars()
                candidate = measured
                candidateSince = timestamp
            } else if !measured.isClose(to: candidate) || timestamp < candidateSince {
                candidate = measured
                candidateSince = timestamp
            } else if timestamp - candidateSince >= LetterboxDetector.holdSeconds {
                applied = measured
                candidate = measured
            }
        }
    }

    private var horizontal = Axis()
    private var vertical = Axis()

    mutating func update(rows: some Collection<Float>, columns: some Collection<Float>, timestamp: Double) -> ContentInsets {
        // A black frame says nothing about the shape of the picture.
        if timestamp.isFinite, let vertical = Self.bars(rows), let horizontal = Self.bars(columns) {
            self.vertical.update(vertical, timestamp: timestamp)
            self.horizontal.update(horizontal, timestamp: timestamp)
        }
        return ContentInsets(left: Self.inset(horizontal.applied.leading), top: Self.inset(vertical.applied.leading),
                             right: Self.inset(horizontal.applied.trailing), bottom: Self.inset(vertical.applied.trailing))
    }

    /// Returns nil if every line is black, and no bars if the black edges do not look like bars.
    private static func bars(_ lines: some Collection<Float>) -> Bars? {
        let values = Array(lines)
        guard let first = values.firstIndex(where: { $0 > blackLevel }),
              let last = values.lastIndex(where: { $0 > blackLevel }) else { return nil }
        let bars = Bars(leading: first, trailing: values.count - 1 - last)
        guard min(bars.leading, bars.trailing) > 0, max(bars.leading, bars.trailing) <= largestBar,
              abs(bars.leading - bars.trailing) <= largestDifference else { return Bars() }
        return bars
    }

    /// The first line with content is known to be inside the picture, so crop to its centre.
    private static func inset(_ lines: Int) -> Double {
        lines == 0 ? 0 : (Double(lines) + 0.5) / Double(lineCount)
    }
}
