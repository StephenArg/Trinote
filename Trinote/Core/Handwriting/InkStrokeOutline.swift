import CoreGraphics
import Foundation

/// How a handwriting stroke becomes the shape that is filled, ported from Trilium v0.109 (`ink_document.ts`:
/// `StrokeBuilder`, `getStrokeOutline`, `outlineToPath`) and from perfect-freehand 1.2.3, the library it draws with
/// (`getStrokePoints`, `getStrokeOutlinePoints`). The arithmetic follows theirs step by step, loops included, so a
/// stroke has the same outline here as there.
enum InkStrokeOutline {
    struct Vector: Equatable {
        var x: Double
        var y: Double

        static func + (a: Vector, b: Vector) -> Vector { Vector(x: a.x + b.x, y: a.y + b.y) }
        static func - (a: Vector, b: Vector) -> Vector { Vector(x: a.x - b.x, y: a.y - b.y) }
        static func * (a: Vector, n: Double) -> Vector { Vector(x: a.x * n, y: a.y * n) }
        static prefix func - (a: Vector) -> Vector { Vector(x: -a.x, y: -a.y) }

        /// perfect-freehand's `per`.
        var perpendicular: Vector { Vector(x: y, y: -x) }
        var length: Double { hypot(x, y) }
        var unit: Vector { let l = length; return Vector(x: x / l, y: y / l) }
        func dot(_ other: Vector) -> Double { x * other.x + y * other.y }
        func distanceSquared(to other: Vector) -> Double { let d = self - other; return d.x * d.x + d.y * d.y }
        func lerp(to other: Vector, _ t: Double) -> Vector { self + (other - self) * t }

        func rotated(around center: Vector, by radians: Double) -> Vector {
            let s = sin(radians)
            let c = cos(radians)
            let px = x - center.x
            let py = y - center.y
            return Vector(x: px * c - py * s + center.x, y: px * s + py * c + center.y)
        }
    }

    /// A point of a stroke after smoothing, as perfect-freehand's `StrokePoint`.
    struct StrokePoint: Equatable {
        var point: Vector
        var pressure: Double
        var vector: Vector
        var distance: Double
        var runningLength: Double
    }

    static let streamline = 0.35
    /// How far each smoothed point moves toward the raw one.
    static let streamlineStep = 0.15 + (1 - streamline) * 0.85
    /// How fast a simulated pressure follows the speed.
    static let pressureRate = 0.275
    private static let fixedPi = Double.pi + 0.0001
    /// The spacing of the points along each side of an outline, as a fraction of the stroke's size (Trilium's
    /// `SMOOTHING`): a light pressure draws a stroke much thinner than its size, whose curves a wider spacing cuts.
    static let smoothing = 0.1
    /// perfect-freehand has a few lengths that don't follow the stroke's size: it leaves the last 3 units off the
    /// sides, puts a dot's second point 1 unit away and draws no radius under 0.01. Trilium outlines strokes at 1000
    /// times their size, which shrinks those lengths to nothing; here they are divided by the same.
    private static let outlineScale = 1000.0

    // MARK: Smoothing

    /// Trilium's `StrokeBuilder`: smooths raw points as they arrive and, for a stroke without real pressure, works
    /// out the pressure from the speed. The live stroke uses it point by point; a finished one runs through it whole.
    struct Builder {
        let size: Double
        let simulatePressure: Bool
        private(set) var points: [StrokePoint] = []
        private var runningLength = 0.0
        private var pastStart = false
        private var pressure = 0.5

        init(size: Double, simulatePressure: Bool) {
            self.size = size
            self.simulatePressure = simulatePressure
        }

        /// Adds a raw point. The `last` point of a finished stroke stays where it is, unsmoothed.
        mutating func add(x: Double, y: Double, pressure rawPressure: Double, last: Bool = false) {
            guard let previous = points.last else {
                points.append(StrokePoint(
                    point: Vector(x: x, y: y), pressure: simulatePressure ? pressure : rawPressure,
                    vector: Vector(x: 1, y: 1), distance: 0, runningLength: 0
                ))
                runningLength = 0
                pastStart = points.count > 1
                pressure = points[0].pressure
                return
            }
            let px = previous.point.x
            let py = previous.point.y
            let point = last ? Vector(x: x, y: y) : Vector(x: px + (x - px) * streamlineStep, y: py + (y - py) * streamlineStep)
            if point.x == px, point.y == py { return }

            let distance = hypot(point.x - px, point.y - py)
            let length = runningLength + distance
            if !last, !pastStart, length < size {
                runningLength = length
                return
            }
            var nextPressure = rawPressure
            if simulatePressure {
                let speed = min(1, distance / size)
                let target = min(1, 1 - speed)
                nextPressure = min(1, pressure + (target - pressure) * (speed * pressureRate))
            }
            points.append(StrokePoint(
                point: point, pressure: nextPressure,
                vector: Vector(x: (px - point.x) / distance, y: (py - point.y) / distance),
                distance: distance, runningLength: length
            ))
            if points.count == 2 {
                // The first point joins the second across the start that is skipped, so it takes the second's pressure
                // too: the pressure a pen reports as it touches down is only an estimate.
                points[0].vector = points[1].vector
                points[0].pressure = nextPressure
            }
            runningLength = length
            pastStart = points.count > 1
            pressure = nextPressure
        }
    }

    /// perfect-freehand's `getStrokePoints`, which Trilium uses only for a stroke of one or two raw points.
    static func shortStrokePoints(_ raw: [Double], size: Double) -> [StrokePoint] {
        var pts: [(x: Double, y: Double, pressure: Double)] = []
        var index = 0
        while index + 2 < raw.count {
            pts.append((raw[index], raw[index + 1], raw[index + 2]))
            index += 3
        }
        guard !pts.isEmpty else { return [] }
        if pts.count == 2 {
            // The points between two are filled in with their pressure, which perfect-freehand would leave at 0.5.
            let first = pts[0]
            let last = pts[1]
            pts.removeLast()
            for step in 1...4 {
                let t = Double(step) / 4
                pts.append((
                    first.x + (last.x - first.x) * t, first.y + (last.y - first.y) * t,
                    first.pressure + (last.pressure - first.pressure) * t
                ))
            }
        }
        if pts.count == 1 {
            pts.append((pts[0].x + 1 / outlineScale, pts[0].y + 1 / outlineScale, pts[0].pressure))
        }

        func pressure(_ value: Double, fallback: Double) -> Double { value >= 0 ? value : fallback }
        var strokePoints = [StrokePoint(
            point: Vector(x: pts[0].x, y: pts[0].y), pressure: pressure(pts[0].pressure, fallback: 0.25),
            vector: Vector(x: 1, y: 1), distance: 0, runningLength: 0
        )]
        var hasReachedMinimumLength = false
        var runningLength = 0.0
        var previous = strokePoints[0]
        let max = pts.count - 1
        for i in 1..<pts.count {
            let raw = Vector(x: pts[i].x, y: pts[i].y)
            // The stroke is finished (`last: true`), so its last point stays where it is.
            let point = i == max ? raw : previous.point.lerp(to: raw, streamlineStep)
            if point == previous.point { continue }
            let distance = hypot(point.y - previous.point.y, point.x - previous.point.x)
            runningLength += distance
            if i < max, !hasReachedMinimumLength {
                if runningLength < size { continue }
                hasReachedMinimumLength = true
            }
            previous = StrokePoint(
                point: point, pressure: pressure(pts[i].pressure, fallback: 0.5),
                vector: (previous.point - point).unit, distance: distance, runningLength: runningLength
            )
            strokePoints.append(previous)
        }
        strokePoints[0].vector = strokePoints.count > 1 ? strokePoints[1].vector : Vector(x: 0, y: 0)
        return strokePoints
    }

    // MARK: Outline

    /// perfect-freehand's `getStrokeOutlinePoints`, without tapers and with round caps, which is how Trilium calls it.
    static func outline(
        of points: [StrokePoint], size: Double, thinning: Double, simulatePressure: Bool
    ) -> [Vector] {
        guard let lastPoint = points.last, size > 0 else { return [] }
        let totalLength = lastPoint.runningLength
        let minDistance = pow(size * smoothing, 2)
        var leftPoints: [Vector] = []
        var rightPoints: [Vector] = []

        var previousPressure = points.prefix(10).reduce(points[0].pressure) { accumulated, current in
            var pressure = current.pressure
            if simulatePressure {
                let sp = min(1, current.distance / size)
                let rp = min(1, 1 - sp)
                pressure = min(1, accumulated + (rp - accumulated) * (sp * pressureRate))
            }
            return (accumulated + pressure) / 2
        }

        var radius = size * (0.5 - thinning * (0.5 - lastPoint.pressure))
        var firstRadius: Double?
        var previousVector = points[0].vector
        var pl = points[0].point
        var pr = pl
        var tl = pl
        var tr = pr
        var isPreviousPointSharpCorner = false

        for i in 0..<points.count {
            var pressure = points[i].pressure
            let point = points[i].point
            let vector = points[i].vector

            // Removes noise from the end of the line.
            if i < points.count - 1, totalLength - points[i].runningLength < 3 / outlineScale { continue }

            if thinning != 0 {
                if simulatePressure {
                    let sp = min(1, points[i].distance / size)
                    let rp = min(1, 1 - sp)
                    pressure = min(1, previousPressure + (rp - previousPressure) * (sp * pressureRate))
                }
                radius = size * (0.5 - thinning * (0.5 - pressure))
            } else {
                radius = size / 2
            }
            if firstRadius == nil { firstRadius = radius }
            radius = max(0.01 / outlineScale, radius)

            let nextVector = (i < points.count - 1 ? points[i + 1] : points[i]).vector
            let nextDot = i < points.count - 1 ? vector.dot(nextVector) : 1.0
            let previousDot = vector.dot(previousVector)
            let isPointSharpCorner = previousDot < 0 && !isPreviousPointSharpCorner
            let isNextPointSharpCorner = nextDot < 0

            if isPointSharpCorner || isNextPointSharpCorner {
                // A sharp corner gets a round cap of its own.
                let offset = previousVector.perpendicular * radius
                let step = 1.0 / 13
                var t = 0.0
                while t <= 1 {
                    tl = (point - offset).rotated(around: point, by: fixedPi * t)
                    leftPoints.append(tl)
                    tr = (point + offset).rotated(around: point, by: fixedPi * -t)
                    rightPoints.append(tr)
                    t += step
                }
                pl = tl
                pr = tr
                if isNextPointSharpCorner { isPreviousPointSharpCorner = true }
                continue
            }
            isPreviousPointSharpCorner = false

            if i == points.count - 1 {
                let offset = vector.perpendicular * radius
                leftPoints.append(point - offset)
                rightPoints.append(point + offset)
                continue
            }

            let offset = nextVector.lerp(to: vector, nextDot).perpendicular * radius
            tl = point - offset
            if i <= 1 || pl.distanceSquared(to: tl) > minDistance {
                leftPoints.append(tl)
                pl = tl
            }
            tr = point + offset
            if i <= 1 || pr.distanceSquared(to: tr) > minDistance {
                rightPoints.append(tr)
                pr = tr
            }
            previousPressure = pressure
            previousVector = vector
        }

        let firstPoint = points[0].point
        let endPoint = points.count > 1 ? lastPoint.point : points[0].point + Vector(x: 1, y: 1)

        if points.count == 1 {
            // A dot: a circle around the point.
            let dotRadius = (firstRadius ?? 0) != 0 ? firstRadius! : radius
            let start = firstPoint + (firstPoint - endPoint).perpendicular.unit * -dotRadius
            var dot: [Vector] = []
            let step = 1.0 / 13
            var t = step
            while t <= 1 {
                dot.append(start.rotated(around: firstPoint, by: fixedPi * 2 * t))
                t += step
            }
            return dot
        }

        var startCap: [Vector] = []
        if let firstRight = rightPoints.first {
            let step = 1.0 / 13
            var t = step
            while t <= 1 {
                startCap.append(firstRight.rotated(around: firstPoint, by: fixedPi * t))
                t += step
            }
        }
        var endCap: [Vector] = []
        let direction = (-lastPoint.vector).perpendicular
        let start = endPoint + direction * radius
        let step = 1.0 / 29
        var t = step
        while t < 1 {
            endCap.append(start.rotated(around: endPoint, by: fixedPi * 3 * t))
            t += step
        }
        return leftPoints + endCap + rightPoints.reversed() + startCap
    }

    /// The outline of a finished stroke (Trilium's `getStrokeOutline`): one of its pieces, as flat `x, y, pressure`
    /// triples. A stroke of one or two points goes through perfect-freehand's own smoothing, which treats them
    /// specially; a longer one through `Builder`, which has worked out any simulated pressure already.
    static func outline(points: [Double], size: Double, isHighlighter: Bool, simulatePressure: Bool, sensitivity: Int?) -> [Vector] {
        let thinning = isHighlighter ? 0 : Double(sensitivity ?? InkFormat.defaultSensitivity) / 100
        if points.count <= 6 {
            return outline(
                of: shortStrokePoints(points, size: size), size: size, thinning: thinning,
                simulatePressure: !isHighlighter && simulatePressure
            )
        }
        var builder = Builder(size: size, simulatePressure: simulatePressure)
        var index = 0
        while index + 2 < points.count {
            builder.add(x: points[index], y: points[index + 1], pressure: points[index + 2], last: index + 5 >= points.count)
            index += 3
        }
        return outline(of: builder.points, size: size, thinning: thinning, simulatePressure: false)
    }

    static func outline(of stroke: InkStroke) -> [Vector] {
        outline(
            points: stroke.points, size: stroke.size, isHighlighter: stroke.isHighlighter,
            simulatePressure: stroke.simulatePressure, sensitivity: stroke.sensitivity
        )
    }

    // MARK: The pen lifting

    private static let liftOffSamples = 3
    private static let liftOffWindow = 5

    /// The raw points of a finished pen stroke without the samples of the pen leaving the screen: up to 3 at its end,
    /// each pressed less than half as hard as the firmest of the 5 before it. A pen still reports them as it lifts,
    /// turning aside or running on, and they would end the stroke in a hook or a ball (Trilium's `trimLiftOff`).
    static func trimmingLiftOff(_ points: [Double]) -> [Double] {
        var end = points.count / 3
        let last = end - liftOffSamples
        while end > max(last, liftOffWindow) {
            let index = end - 1
            var firmest = 0.0
            for i in (index - liftOffWindow)..<index { firmest = max(firmest, points[i * 3 + 2]) }
            if points[index * 3 + 2] >= firmest / 2 { break }
            end = index
        }
        return end * 3 == points.count ? points : Array(points.prefix(end * 3))
    }

    // MARK: Path

    /// Adds a closed subpath through the midpoints of the outline's edges, curved at its points (Trilium's
    /// `outlineToPath`). perfect-freehand's outlines all wind the same way, so several in one path fill as their
    /// union under the non-zero rule.
    static func add(_ outline: [Vector], to path: CGMutablePath) {
        guard outline.count >= 2 else { return }
        path.move(to: CGPoint(x: outline[0].x, y: outline[0].y))
        for i in 0..<outline.count {
            let current = outline[i]
            let next = outline[(i + 1) % outline.count]
            path.addQuadCurve(
                to: CGPoint(x: (current.x + next.x) / 2, y: (current.y + next.y) / 2),
                control: CGPoint(x: current.x, y: current.y)
            )
        }
        path.closeSubpath()
    }

    static func path(for stroke: InkStroke) -> CGPath {
        let path = CGMutablePath()
        add(outline(of: stroke), to: path)
        return path
    }

    // MARK: Hit testing

    /// Whether the segment from `a` to `b`, widened by `radius`, touches the centre line of the stroke (Trilium's
    /// `strokeHitsSegment`, which is how its stroke eraser decides).
    static func strokeHitsSegment(_ stroke: InkStroke, from a: CGPoint, to b: CGPoint, radius: Double) -> Bool {
        let reach = radius + stroke.size / 2
        let bounds = stroke.bounds
        if max(a.x, b.x) + reach < bounds.minX || min(a.x, b.x) - reach > bounds.maxX
            || max(a.y, b.y) + reach < bounds.minY || min(a.y, b.y) - reach > bounds.maxY { return false }
        let points = stroke.points
        let reachSquared = reach * reach
        if points.count == 3 {
            return pointToSegmentSquared(points[0], points[1], a.x, a.y, b.x, b.y) <= reachSquared
        }
        var index = 0
        while index + 5 < points.count {
            if segmentToSegmentSquared(points[index], points[index + 1], points[index + 3], points[index + 4], a.x, a.y, b.x, b.y) <= reachSquared {
                return true
            }
            index += 3
        }
        return false
    }

    static func pointToSegmentSquared(_ px: Double, _ py: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> Double {
        let dx = bx - ax
        let dy = by - ay
        let lengthSquared = dx * dx + dy * dy
        let t = lengthSquared == 0 ? 0 : max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / lengthSquared))
        let cx = ax + t * dx - px
        let cy = ay + t * dy - py
        return cx * cx + cy * cy
    }

    private static func segmentToSegmentSquared(
        _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double, _ cx: Double, _ cy: Double, _ dx: Double, _ dy: Double
    ) -> Double {
        func side(_ px: Double, _ py: Double, _ qx: Double, _ qy: Double, _ rx: Double, _ ry: Double) -> Double {
            let value = (qx - px) * (ry - py) - (qy - py) * (rx - px)
            return value > 0 ? 1 : (value < 0 ? -1 : 0)
        }
        if side(ax, ay, bx, by, cx, cy) != side(ax, ay, bx, by, dx, dy), side(cx, cy, dx, dy, ax, ay) != side(cx, cy, dx, dy, bx, by) {
            return 0
        }
        return min(
            min(pointToSegmentSquared(ax, ay, cx, cy, dx, dy), pointToSegmentSquared(bx, by, cx, cy, dx, dy)),
            min(pointToSegmentSquared(cx, cy, ax, ay, bx, by), pointToSegmentSquared(dx, dy, ax, ay, bx, by))
        )
    }
}

/// The colour a stroke is drawn in. The saved colour is never changed: a colour that would vanish against the paper
/// (dark ink in a dark theme, near-white ink in a light one) is drawn with its lightness mirrored, as Trilium's
/// `adaptInkColor` does.
enum InkColor {
    /// `#rgb` or `#rrggbb` as red, green and blue from 0 to 255.
    static func parseHex(_ color: String) -> [Int]? {
        let trimmed = color.trimmingCharacters(in: .whitespaces)
        guard trimmed.range(of: "^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$", options: .regularExpression) != nil else { return nil }
        var hex = String(trimmed.dropFirst())
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        return stride(from: 0, to: 6, by: 2).compactMap { start in
            let from = hex.index(hex.startIndex, offsetBy: start)
            return Int(hex[from..<hex.index(from, offsetBy: 2)], radix: 16)
        }
    }

    /// The saved colour as it is drawn in a dark or a light theme, as `#rrggbb` when it was changed.
    static func adapted(_ color: String, isDark: Bool) -> String {
        guard let rgb = parseHex(color), let highest = rgb.max(), let lowest = rgb.min() else { return color }
        let lightness = Double(highest + lowest) / 2 / 255
        let isHidden = isDark ? lightness < 0.5 : lightness >= 0.9
        guard isHidden else { return color }
        let shift = 255 - highest - lowest
        return "#" + rgb.map { String(format: "%02x", $0 + shift) }.joined()
    }

    /// A CSS colour as this app can draw it: `#rgb`, `#rrggbb`, `rgb(…)` and `rgba(…)`. Anything else is `nil`.
    static func cgColor(_ color: String) -> CGColor? {
        if let rgb = parseHex(color) {
            return CGColor(srgbRed: CGFloat(rgb[0]) / 255, green: CGFloat(rgb[1]) / 255, blue: CGFloat(rgb[2]) / 255, alpha: 1)
        }
        let trimmed = color.trimmingCharacters(in: .whitespaces).lowercased()
        guard trimmed.hasPrefix("rgb") else { return nil }
        let numbers = trimmed.split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
        guard numbers.count >= 3 else { return nil }
        return CGColor(
            srgbRed: CGFloat(numbers[0]) / 255, green: CGFloat(numbers[1]) / 255, blue: CGFloat(numbers[2]) / 255,
            alpha: numbers.count > 3 ? CGFloat(numbers[3]) : 1
        )
    }
}
