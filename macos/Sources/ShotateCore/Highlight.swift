import CoreGraphics

/// A drag produces an ordinary filled rectangle. Keep the pointer's starting point
/// separate from its corners so a shaky hand never shifts the center of the line.
public struct Highlight {
    private let seed: Mark
    private let pixelsPerPoint: CGFloat
    private let density: CGFloat
    private let bounds: CGRect

    public init(start: CGPoint, color: RGBA, size: StrokeSize, dpi: CGFloat, pixelsPerPoint: CGFloat, bounds: CGRect) {
        seed = Mark(tool: .highlight, color: color, size: size, start: start, end: start)
        self.pixelsPerPoint = pixelsPerPoint
        self.bounds = bounds
        // Ink follows the image's resolution. The movement threshold follows the editor zoom.
        density = min(2, max(1, dpi / 72))
    }

    private static func thickness(_ size: StrokeSize) -> CGFloat {
        switch size {
        case .thin: 12
        case .medium: 20
        case .thick: 28
        }
    }

    public func drag(to p: CGPoint, shift: Bool) -> (mark: Mark, axis: Axis)? {
        let a = seed.start
        let dx = abs(p.x - a.x), dy = abs(p.y - a.y)
        guard (shift ? dx : hypot(dx, dy)) > 3 * pixelsPerPoint else { return nil }
        var m = seed
        let jitter = 4 * pixelsPerPoint
        let horizontal = shift || (dx > dy && dy <= jitter)
        guard horizontal || (dy > dx && dx <= jitter) else {
            m.end = p
            return (m, Axis(rect: m.rect))
        }
        m.end = horizontal ? CGPoint(x: p.x, y: a.y) : CGPoint(x: a.x, y: p.y)
        let center = horizontal ? a.y : a.x
        let axis = Axis(horizontal: horizontal, line: center, density: density)
        // All four edges count as inside. A deliberate drag past the edge can still extend the canvas.
        func inside(_ point: CGPoint) -> Bool {
            (bounds.minX...bounds.maxX).contains(point.x) && (bounds.minY...bounds.maxY).contains(point.y)
        }
        let limit = inside(a) && inside(p) ? bounds : .infinite
        return (axis.placed(m, at: center, thickness: Self.thickness(m.size) * density, within: limit), axis)
    }

    /// A short sweep can be wider than it is long. Remember its direction through
    /// size changes. For a hand-drawn area, keep the longer side (width on a tie).
    public struct Axis {
        private let horizontal: Bool
        private let line: CGFloat?
        private let density: CGFloat

        fileprivate init(horizontal: Bool, line: CGFloat?, density: CGFloat) {
            self.horizontal = horizontal
            self.line = line
            self.density = density
        }

        public init(rect: CGRect) { self.init(horizontal: rect.width >= rect.height, line: nil, density: 1) }

        /// Slide the band inward before reducing its thickness. A tiny image can be thinner than the pen.
        fileprivate func placed(_ mark: Mark, at center: CGFloat, thickness: CGFloat, within bounds: CGRect) -> Mark {
            let lower = horizontal ? bounds.minY : bounds.minX
            let upper = horizontal ? bounds.maxY : bounds.maxX
            let span = min(thickness, upper - lower)
            let start = min(max(center - span / 2, lower), upper - span)
            let end = max(min(center + span / 2, upper), lower + span)
            let key: WritableKeyPath<CGPoint, CGFloat> = horizontal ? \.y : \.x
            let forward = mark.start[keyPath: key] <= mark.end[keyPath: key]
            var m = mark
            m.start[keyPath: key] = forward ? start : end
            m.end[keyPath: key] = forward ? end : start
            return m
        }

        public func resized(_ mark: Mark, to size: StrokeSize, within bounds: CGRect) -> Mark {
            guard mark.size != size else { return mark }
            let limit = bounds.contains(mark.rect) ? bounds : .infinite
            var m = mark
            m.size = size
            let old = Highlight.thickness(mark.size), new = Highlight.thickness(size)
            // Grow and shrink around the original line, unless the person has moved or reshaped it.
            if let line, placed(mark, at: line, thickness: old * density, within: limit).rect == mark.rect {
                return placed(m, at: line, thickness: new * density, within: limit)
            }
            let center = horizontal ? mark.rect.midY : mark.rect.midX
            let span = horizontal ? mark.rect.height : mark.rect.width
            return placed(m, at: center, thickness: span * new / old, within: limit)
        }
    }
}
