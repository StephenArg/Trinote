import CoreGraphics
import Foundation

/// What Trilium v0.108 does to handwriting beyond drawing it, ported from its client: making a shape of a stroke the
/// pen rests at the end of (`ink_shapes.ts` and `pathToPoints` in `handwriting.ts`), cutting strokes with the partial
/// eraser (`splitStroke` in `ink_document.ts`) and choosing and moving a selection (`ink_selection.ts`). Points are
/// flat `x, y, pressure` triples in world units throughout, as in the saved note.
enum InkGeometry {
    // MARK: Shapes

    struct Line: Equatable {
        var fromX: Double
        var fromY: Double
        var toX: Double
        var toY: Double
    }

    struct Ellipse: Equatable {
        var centerX: Double
        var centerY: Double
        var radiusX: Double
        var radiusY: Double
        /// In degrees, clockwise on the screen.
        var angle: Double
    }

    struct Arrow: Equatable {
        var line: Line
        var barbLength: Double
        /// The angle between each barb and the shaft, in degrees.
        var barbAngle: Double
    }

    private static let lineDeviation = 0.1
    private static let lineDetour = 1.25
    private static let angleStep = 0.5
    private static let axisSnap = 15.0
    private static let sideDeviation = 0.14
    private static let cornerSkew = 25.0
    private static let minTriangleAngle = 15.0
    private static let triangleAxisSnap = 10.0
    private static let minRound = 0.75
    private static let maxRound = 1.35
    private static let closingGap = 0.12
    private static let ellipseDeviation = 0.2
    private static let circleRatio = 0.85
    private static let maxStrokePoints = 4000
    private static let ellipseStep = 6.0
    private static let minEllipsePoints = 24
    private static let maxEllipsePoints = 160
    private static let tipRetreat = 0.03
    private static let minBarb = 0.1
    private static let maxBarb = 0.6
    private static let minBarbAngle = 10.0
    private static let maxBarbAngle = 70.0
    private static let minBarbReturn = 0.3
    private static let maxBarbReturn = 0.9
    private static let barbReturnGap = 0.3
    private static let barbDetour = 1.3
    private static let cornerStep = 1.0
    private static let cornerSigns: [(Double, Double)] = [(-1, -1), (1, -1), (1, 1), (-1, 1)]

    private static func degrees(_ radians: Double) -> Double { radians * 180 / .pi }
    private static func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }

    /// The line between the ends of a stroke drawn as a straight line, or `nil`.
    static func recognizeLine(_ points: [Double], minLength: Double) -> Line? {
        guard points.count >= 6 else { return nil }
        let fromX = points[0], fromY = points[1]
        let toX = points[points.count - 3], toY = points[points.count - 2]
        let dx = toX - fromX, dy = toY - fromY
        let length = hypot(dx, dy)
        if length < minLength || length == 0 { return nil }
        var pathLength = 0.0
        var i = 3
        while i + 2 < points.count {
            let deviation = abs((points[i] - fromX) * dy - (points[i + 1] - fromY) * dx) / length
            if deviation > lineDeviation * length { return nil }
            pathLength += hypot(points[i] - points[i - 3], points[i + 1] - points[i - 2])
            i += 3
        }
        if pathLength > lineDetour * length { return nil }
        return Line(fromX: fromX, fromY: fromY, toX: toX, toY: toY)
    }

    /// The four corners of the rectangle a stroke was drawn as, or `nil`.
    static func recognizeRectangle(_ points: [Double], minSize: Double) -> [[Double]]? {
        guard points.count >= 12, let corners = findCorners(points) else { return nil }
        let sides = getSides(corners)
        let width = (sides[0].length + sides[2].length) / 2
        let height = (sides[1].length + sides[3].length) / 2
        let shortSide = min(width, height)
        if shortSide < minSize || sides.map(\.length).min() == 0 { return nil }
        if getCornerAngles(sides).contains(where: { abs($0 - 90) > cornerSkew }) { return nil }
        if !goesAround(points, corners: corners, sides: sides, tolerance: sideDeviation * shortSide) { return nil }

        let alongX = sides[0].x - sides[2].x + sides[1].y - sides[3].y
        let alongY = sides[0].y - sides[2].y - sides[1].x + sides[3].x
        var angle = degrees(atan2(alongY, alongX))
        let axis = InkFormat.jsRound(angle / 90) * 90
        if abs(angle - axis) <= axisSnap { angle = axis }
        let c = cos(radians(angle)), s = sin(radians(angle))
        let centerX = (corners[0][0] + corners[1][0] + corners[2][0] + corners[3][0]) / 4
        let centerY = (corners[0][1] + corners[1][1] + corners[2][1] + corners[3][1]) / 4
        return cornerSigns.map { signU, signV in
            [centerX + (signU * width * c - signV * height * s) / 2, centerY + (signU * width * s + signV * height * c) / 2]
        }
    }

    /// The three corners of the triangle a stroke was drawn as, or `nil`.
    static func recognizeTriangle(_ points: [Double], minSize: Double) -> [[Double]]? {
        guard points.count >= 12 else { return nil }
        let corners = findTriangleCorners(points)
        let sides = getSides(corners)
        let shortSide = sides.map(\.length).min() ?? 0
        if shortSide < minSize { return nil }
        if getCornerAngles(sides).contains(where: { !($0 >= minTriangleAngle) }) { return nil }
        if !goesAround(points, corners: corners, sides: sides, tolerance: sideDeviation * shortSide) { return nil }

        var turn = Double.infinity
        for side in sides {
            let angle = degrees(atan2(side.y, side.x))
            let offAxis = angle - InkFormat.jsRound(angle / 90) * 90
            if abs(offAxis) < abs(turn) { turn = offAxis }
        }
        if abs(turn) > triangleAxisSnap { return corners }
        let c = cos(radians(-turn)), s = sin(radians(-turn))
        let centerX = (corners[0][0] + corners[1][0] + corners[2][0]) / 3
        let centerY = (corners[0][1] + corners[1][1] + corners[2][1]) / 3
        return corners.map { corner in
            [centerX + (corner[0] - centerX) * c - (corner[1] - centerY) * s, centerY + (corner[0] - centerX) * s + (corner[1] - centerY) * c]
        }
    }

    /// The ellipse a stroke was drawn as, or `nil`.
    static func recognizeEllipse(_ stroke: [Double], minSize: Double) -> Ellipse? {
        guard stroke.count >= 12, stroke.count <= 3 * maxStrokePoints else { return nil }
        let points = trimToLoop(stroke)
        let box = fitBox(points, angle: getLongAxisAngle(points))
        var radiusX = box.width / 2
        var radiusY = box.height / 2
        if min(radiusX, radiusY) * 2 < minSize { return nil }
        let centerU = (box.minU + box.maxU) / 2
        let centerV = (box.minV + box.maxV) / 2
        var pathLength = 0.0
        var i = 0
        while i + 2 < points.count {
            let u = points[i] * box.cos + points[i + 1] * box.sin - centerU
            let v = points[i + 1] * box.cos - points[i] * box.sin - centerV
            if abs(hypot(u / radiusX, v / radiusY) - 1) > ellipseDeviation { return nil }
            if i > 0 { pathLength += hypot(points[i] - points[i - 3], points[i + 1] - points[i - 2]) }
            i += 3
        }
        let perimeter = ellipsePerimeter(radiusX, radiusY)
        if pathLength < minRound * perimeter || pathLength > maxRound * perimeter { return nil }
        if getClosingGap(points) > closingGap * perimeter / 2 { return nil }

        var angle = box.angle
        let quarters = InkFormat.jsRound(angle / 90)
        if min(radiusX, radiusY) >= circleRatio * max(radiusX, radiusY) {
            radiusX = (radiusX + radiusY) / 2
            radiusY = radiusX
            angle = 0
        } else if abs(angle - quarters * 90) <= axisSnap {
            if Int(quarters) % 2 != 0 { swap(&radiusX, &radiusY) }
            angle = 0
        }
        return Ellipse(
            centerX: centerU * box.cos - centerV * box.sin, centerY: centerU * box.sin + centerV * box.cos,
            radiusX: radiusX, radiusY: radiusY, angle: angle
        )
    }

    static func ellipseToPoints(_ ellipse: Ellipse, pressure: Double) -> [Double] {
        let c = cos(radians(ellipse.angle)), s = sin(radians(ellipse.angle))
        let steps = Int((ellipsePerimeter(ellipse.radiusX, ellipse.radiusY) / ellipseStep).rounded(.up))
        let count = max(minEllipsePoints, min(maxEllipsePoints, steps))
        var points: [Double] = []
        for i in 0...count {
            let x = ellipse.radiusX * cos(2 * .pi * Double(i) / Double(count))
            let y = ellipse.radiusY * sin(2 * .pi * Double(i) / Double(count))
            points += [ellipse.centerX + x * c - y * s, ellipse.centerY + x * s + y * c, pressure]
        }
        return points
    }

    /// The arrow a stroke was drawn as: along the shaft to the tip, out along one barb, back and out along the other.
    static func recognizeArrow(_ points: [Double], minSize: Double) -> Arrow? {
        let count = points.count / 3
        guard count >= 8 else { return nil }
        let fromX = points[0], fromY = points[1]
        func fromStart(_ i: Int) -> Double { hypot(points[3 * i] - fromX, points[3 * i + 1] - fromY) }
        var reach = 0.0
        for i in 1..<count { reach = max(reach, fromStart(i)) }
        var tip = 0
        var shaftLength = 0.0
        for i in 1..<count {
            let distance = fromStart(i)
            if distance > shaftLength {
                shaftLength = distance
                tip = i
            } else if distance < shaftLength - tipRetreat * reach {
                break
            }
        }
        let toX = points[3 * tip], toY = points[3 * tip + 1]
        guard recognizeLine(Array(points[0..<(3 * tip + 3)]), minLength: minSize) != nil else { return nil }

        var along = [0.0]
        var away = [0.0]
        if tip + 1 < count {
            for i in (tip + 1)..<count {
                let step = hypot(points[3 * i] - points[3 * i - 3], points[3 * i + 1] - points[3 * i - 2])
                along.append(along[along.count - 1] + step)
                away.append(hypot(points[3 * i] - toX, points[3 * i + 1] - toY))
            }
        }
        let headLength = along[along.count - 1]
        var back = -1
        for i in 0..<away.count {
            if along[i] < minBarbReturn * headLength || along[i] > maxBarbReturn * headLength { continue }
            if back < 0 || away[i] < away[back] { back = i }
        }
        guard back >= 0 else { return nil }
        func furthest(_ from: Int, _ to: Int) -> Int {
            var best = from
            for i in from...to where away[i] > away[best] { best = i }
            return best
        }
        let barbs = [furthest(0, back), furthest(back, away.count - 1)]
        let shortBarb = min(away[barbs[0]], away[barbs[1]])
        let longBarb = max(away[barbs[0]], away[barbs[1]])
        if shortBarb < minBarb * shaftLength || longBarb > maxBarb * shaftLength { return nil }
        if away[back] > barbReturnGap * shortBarb { return nil }
        if headLength > barbDetour * (2 * away[barbs[0]] + away[barbs[1]]) { return nil }

        let angles = barbs.map { barb -> Double in
            let x = points[3 * (tip + barb)] - toX
            let y = points[3 * (tip + barb) + 1] - toY
            let cross = (fromX - toX) * y - (fromY - toY) * x
            let dot = (fromX - toX) * x + (fromY - toY) * y
            return degrees(atan2(cross, dot))
        }
        if angles[0] * angles[1] >= 0 { return nil }
        if angles.contains(where: { abs($0) < minBarbAngle || abs($0) > maxBarbAngle }) { return nil }
        return Arrow(
            line: Line(fromX: fromX, fromY: fromY, toX: toX, toY: toY),
            barbLength: (shortBarb + longBarb) / 2,
            barbAngle: (abs(angles[0]) + abs(angles[1])) / 2
        )
    }

    static func arrowToPoints(_ arrow: Arrow, pressure: Double) -> [Double] {
        let line = arrow.line
        let shaftAngle = atan2(line.fromY - line.toY, line.fromX - line.toX)
        func barb(_ side: Double) -> [Double] {
            let angle = shaftAngle + side * radians(arrow.barbAngle)
            return [line.toX + arrow.barbLength * cos(angle), line.toY + arrow.barbLength * sin(angle)]
        }
        return pathToPoints([[line.fromX, line.fromY], [line.toX, line.toY], barb(1), [line.toX, line.toY], barb(-1)], pressure: pressure)
    }

    /// The points of the shape a stroke was drawn as, at one pressure: a rectangle, a triangle, an ellipse or an arrow.
    static func shapeToPoints(_ points: [Double], minSize: Double, pressure: Double) -> [Double]? {
        if let corners = recognizeRectangle(points, minSize: minSize) ?? recognizeTriangle(points, minSize: minSize) {
            return polygonToPoints(corners, pressure: pressure)
        }
        if let ellipse = recognizeEllipse(points, minSize: minSize) { return ellipseToPoints(ellipse, pressure: pressure) }
        return recognizeArrow(points, minSize: minSize).map { arrowToPoints($0, pressure: pressure) }
    }

    /// A stroke along `line` at one pressure. The middle point keeps it out of a two-point stroke's outline.
    static func lineToPoints(_ line: Line, pressure: Double) -> [Double] {
        [line.fromX, line.fromY, pressure, (line.fromX + line.toX) / 2, (line.fromY + line.toY) / 2, pressure, line.toX, line.toY, pressure]
    }

    /// A stroke around a closed polygon, starting and ending in the middle of its first side.
    static func polygonToPoints(_ corners: [[Double]], pressure: Double) -> [Double] {
        let start = [(corners[0][0] + corners[1][0]) / 2, (corners[0][1] + corners[1][1]) / 2]
        return pathToPoints([start] + Array(corners.dropFirst()) + [corners[0], start], pressure: pressure)
    }

    /// A stroke along straight segments between `vertices`, its points crowding toward each inner corner so the
    /// smoothing rounds the corner by about a unit (Trilium's `pathToPoints`).
    static func pathToPoints(_ vertices: [[Double]], pressure: Double) -> [Double] {
        var points = [vertices[0][0], vertices[0][1], pressure]
        for index in 0..<(vertices.count - 1) {
            let fromX = vertices[index][0], fromY = vertices[index][1]
            let toX = vertices[index + 1][0], toY = vertices[index + 1][1]
            let length = hypot(toX - fromX, toY - fromY)
            if length == 0 { continue }
            func add(_ distance: Double) {
                points += [fromX + (toX - fromX) * distance / length, fromY + (toY - fromY) * distance / length, pressure]
            }
            var steps: [Double] = []
            var step = cornerStep
            while step < length / 2 {
                steps.append(step)
                step *= 2
            }
            if index > 0 { steps.forEach(add) }
            add(length / 2)
            if index + 2 < vertices.count { steps.reversed().forEach { add(length - $0) } }
            add(length)
        }
        return points
    }

    private static func getLongAxisAngle(_ points: [Double]) -> Double {
        var total = 0.0, middleX = 0.0, middleY = 0.0
        var segments: [(Double, Double, Double)] = []
        var i = 3
        while i + 2 < points.count {
            let length = hypot(points[i] - points[i - 3], points[i + 1] - points[i - 2])
            let x = (points[i] + points[i - 3]) / 2
            let y = (points[i + 1] + points[i - 2]) / 2
            segments.append((x, y, length))
            total += length
            middleX += x * length
            middleY += y * length
            i += 3
        }
        if total == 0 { return 0 }
        var spreadX = 0.0, spreadY = 0.0, spreadBoth = 0.0
        for (x, y, length) in segments {
            let dx = x - middleX / total, dy = y - middleY / total
            spreadX += dx * dx * length
            spreadY += dy * dy * length
            spreadBoth += dx * dy * length
        }
        return atan2(2 * spreadBoth, spreadX - spreadY) * 90 / .pi
    }

    private static func ellipsePerimeter(_ rx: Double, _ ry: Double) -> Double {
        .pi * (3 * (rx + ry) - sqrt((3 * rx + ry) * (rx + 3 * ry)))
    }

    private struct Side { var x: Double; var y: Double; var length: Double }

    private static func getSides(_ corners: [[Double]]) -> [Side] {
        corners.enumerated().map { index, corner in
            let next = corners[(index + 1) % corners.count]
            return Side(x: next[0] - corner[0], y: next[1] - corner[1], length: hypot(next[0] - corner[0], next[1] - corner[1]))
        }
    }

    private static func getCornerAngles(_ sides: [Side]) -> [Double] {
        sides.enumerated().map { index, side in
            let previous = sides[(index + sides.count - 1) % sides.count]
            let cosine = -(side.x * previous.x + side.y * previous.y) / (side.length * previous.length)
            return degrees(acos(max(-1, min(1, cosine))))
        }
    }

    private static func goesAround(_ points: [Double], corners: [[Double]], sides: [Side], tolerance: Double) -> Bool {
        var pathLength = 0.0
        var i = 0
        while i + 2 < points.count {
            let deviation = corners.enumerated().map { index, corner -> Double in
                let next = corners[(index + 1) % corners.count]
                return pointToSegmentSquared(points[i], points[i + 1], corner[0], corner[1], next[0], next[1])
            }.min() ?? 0
            if deviation > tolerance * tolerance { return false }
            if i > 0 { pathLength += hypot(points[i] - points[i - 3], points[i + 1] - points[i - 2]) }
            i += 3
        }
        let perimeter = sides.reduce(0) { $0 + $1.length }
        return pathLength >= minRound * perimeter && pathLength <= maxRound * perimeter
            && getClosingGap(points) <= closingGap * perimeter / 2
    }

    private static func findTriangleCorners(_ points: [Double]) -> [[Double]] {
        let count = Double(points.count / 3)
        var middleX = 0.0, middleY = 0.0
        var i = 0
        while i + 2 < points.count {
            middleX += points[i] / count
            middleY += points[i + 1] / count
            i += 3
        }
        func furthest(_ distance: (Double, Double) -> Double) -> [Double] {
            var best = [points[0], points[1]]
            var bestDistance = -Double.infinity
            var j = 0
            while j + 2 < points.count {
                let candidate = distance(points[j], points[j + 1])
                if candidate > bestDistance {
                    bestDistance = candidate
                    best = [points[j], points[j + 1]]
                }
                j += 3
            }
            return best
        }
        let first = furthest { hypot($0 - middleX, $1 - middleY) }
        let second = furthest { hypot($0 - first[0], $1 - first[1]) }
        let third = furthest { abs(($0 - first[0]) * (second[1] - first[1]) - ($1 - first[1]) * (second[0] - first[0])) }
        return [first, second, third]
    }

    private static func findCorners(_ points: [Double]) -> [[Double]]? {
        let box = fitSmallestBox(points)
        if box.width == 0 || box.height == 0 { return nil }
        var corners = cornerSigns.map { _ in [0.0, 0.0] }
        var reaches = cornerSigns.map { _ in -Double.infinity }
        var i = 0
        while i + 2 < points.count {
            let u = (points[i] * box.cos + points[i + 1] * box.sin - (box.minU + box.maxU) / 2) / box.width
            let v = (points[i + 1] * box.cos - points[i] * box.sin - (box.minV + box.maxV) / 2) / box.height
            for (index, sign) in cornerSigns.enumerated() {
                let reach = sign.0 * u + sign.1 * v
                if reach > reaches[index] {
                    reaches[index] = reach
                    corners[index] = [points[i], points[i + 1]]
                }
            }
            i += 3
        }
        return corners
    }

    private struct Box {
        var angle: Double, cos: Double, sin: Double, minU: Double, maxU: Double, minV: Double, maxV: Double
        var width: Double { maxU - minU }
        var height: Double { maxV - minV }
    }

    private static func fitSmallestBox(_ points: [Double]) -> Box {
        var box = fitBox(points, angle: 0)
        var angle = angleStep
        while angle < 90 {
            let candidate = fitBox(points, angle: angle)
            if candidate.width * candidate.height < box.width * box.height { box = candidate }
            angle += angleStep
        }
        return box
    }

    private static func fitBox(_ points: [Double], angle: Double) -> Box {
        let c = cos(radians(angle)), s = sin(radians(angle))
        var minU = Double.infinity, maxU = -Double.infinity, minV = Double.infinity, maxV = -Double.infinity
        var i = 0
        while i + 2 < points.count {
            let u = points[i] * c + points[i + 1] * s
            let v = points[i + 1] * c - points[i] * s
            minU = min(minU, u); maxU = max(maxU, u); minV = min(minV, v); maxV = max(maxV, v)
            i += 3
        }
        return Box(angle: angle, cos: c, sin: s, minU: minU, maxU: maxU, minV: minV, maxV: maxV)
    }

    private static func trimToLoop(_ points: [Double]) -> [Double] {
        let count = points.count / 3
        let quarter = max(1, count / 4)
        var from = 0, to = count - 1
        var gap = Double.infinity
        for i in 0..<quarter {
            for j in (count - quarter)..<count {
                let distance = hypot(points[3 * i] - points[3 * j], points[3 * i + 1] - points[3 * j + 1])
                if distance < gap {
                    gap = distance
                    from = i
                    to = j
                }
            }
        }
        return Array(points[(3 * from)..<(3 * to + 3)])
    }

    private static func getClosingGap(_ points: [Double]) -> Double {
        let last = points.count - 3
        let quarter = max(1, points.count / 12)
        var gap = Double.infinity
        for k in 0..<quarter {
            gap = min(
                gap,
                hypot(points[3 * k] - points[last], points[3 * k + 1] - points[last + 1]),
                hypot(points[last - 3 * k] - points[0], points[last - 3 * k + 1] - points[1])
            )
        }
        return gap
    }

    static func pointToSegmentSquared(_ px: Double, _ py: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> Double {
        let dx = bx - ax, dy = by - ay
        let lengthSquared = dx * dx + dy * dy
        let t = lengthSquared == 0 ? 0 : max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / lengthSquared))
        let cx = ax + t * dx - px, cy = ay + t * dy - py
        return cx * cx + cy * cy
    }

    // MARK: The partial eraser

    private static let minCut = 1e-6

    /// The pieces of one piece of a stroke left outside the eraser (the segment from `a` to `b` widened by
    /// `radius`), or `nil` when the eraser misses its ink. A stroke whose width followed the speed keeps the
    /// pressure it simulated, so each piece keeps its width (Trilium's `cutPiece`).
    static func cutPiece(_ stroke: InkStroke, from a: CGPoint, to b: CGPoint, radius: Double) -> [[Double]]? {
        let thinning = stroke.isHighlighter ? 0 : Double(stroke.sensitivity ?? InkFormat.defaultSensitivity) / 100
        guard InkStrokeOutline.strokeHitsSegment(stroke, from: a, to: b, radius: radius + stroke.size * thinning / 2) else { return nil }
        let points = stroke.simulatePressure ? withSimulatedPressure(stroke) : stroke.points
        func reach(_ pressure: Double) -> Double { radius + stroke.size * (0.5 - thinning * (0.5 - pressure)) }
        if points.count < 6 {
            let r = reach(points[2])
            return pointToSegmentSquared(points[0], points[1], a.x, a.y, b.x, b.y) <= r * r ? [] : nil
        }
        var pieces: [[Double]] = []
        var piece: [Double]? = Array(points[0..<3])
        var hit = false
        var i = 0
        while i + 5 < points.count {
            guard let covered = coveredInterval(
                points[i], points[i + 1], points[i + 3], points[i + 4], a.x, a.y, b.x, b.y, reach(max(points[i + 2], points[i + 5]))
            ) else {
                if piece == nil { piece = Array(points[i..<(i + 3)]) }
                piece! += [points[i + 3], points[i + 4], points[i + 5]]
                i += 3
                continue
            }
            hit = true
            if var current = piece {
                if covered.from > 0 { current += interpolatePoint(points, i, covered.from) }
                pieces.append(current)
                piece = nil
            }
            if covered.to < 1 {
                piece = interpolatePoint(points, i, covered.to) + [points[i + 3], points[i + 4], points[i + 5]]
            }
            i += 3
        }
        guard hit else { return nil }
        if let piece { pieces.append(piece) }
        return pieces.filter { $0.count >= 6 }
    }

    private static func withSimulatedPressure(_ stroke: InkStroke) -> [Double] {
        var builder = InkStrokeOutline.Builder(size: stroke.size, simulatePressure: stroke.simulatePressure)
        var points = stroke.points
        var i = 0
        while i + 2 < points.count {
            builder.add(x: points[i], y: points[i + 1], pressure: points[i + 2], last: i + 5 >= points.count)
            if let last = builder.points.last { points[i + 2] = last.pressure }
            i += 3
        }
        return points
    }

    private static func interpolatePoint(_ points: [Double], _ i: Int, _ t: Double) -> [Double] {
        [
            points[i] + (points[i + 3] - points[i]) * t,
            points[i + 1] + (points[i + 4] - points[i + 1]) * t,
            points[i + 2] + (points[i + 5] - points[i + 2]) * t,
        ]
    }

    private static func coveredInterval(
        _ px: Double, _ py: Double, _ qx: Double, _ qy: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double, _ reach: Double
    ) -> (from: Double, to: Double)? {
        let dx = qx - px, dy = qy - py
        var from = Double.infinity, to = -Double.infinity
        func include(_ start: Double, _ end: Double) {
            guard start <= end else { return }
            from = min(from, start)
            to = max(to, end)
        }
        let lengthSquared = dx * dx + dy * dy
        for (cx, cy) in [(ax, ay), (bx, by)] {
            let ox = px - cx, oy = py - cy
            let half = ox * dx + oy * dy
            let rest = ox * ox + oy * oy - reach * reach
            if lengthSquared == 0 {
                if rest <= 0 { include(0, 1) }
                continue
            }
            let discriminant = half * half - lengthSquared * rest
            if discriminant < 0 { continue }
            let root = sqrt(discriminant)
            include((-half - root) / lengthSquared, (-half + root) / lengthSquared)
        }
        let eraserLength = hypot(bx - ax, by - ay)
        if eraserLength > 0 {
            let ux = (bx - ax) / eraserLength, uy = (by - ay) / eraserLength
            var start = -Double.infinity, end = Double.infinity
            func clamp(_ value: Double, _ step: Double, _ low: Double, _ high: Double) {
                if step == 0 {
                    if value < low || value > high { (start, end) = (.infinity, -.infinity) }
                    return
                }
                let first = (low - value) / step, second = (high - value) / step
                start = max(start, min(first, second))
                end = min(end, max(first, second))
            }
            clamp((px - ax) * ux + (py - ay) * uy, dx * ux + dy * uy, 0, eraserLength)
            clamp((py - ay) * ux - (px - ax) * uy, dy * ux - dx * uy, -reach, reach)
            include(start, end)
        }
        from = max(0, from)
        to = min(1, to)
        if from > to || (lengthSquared > 0 && (to - from) * sqrt(lengthSquared) < minCut) { return nil }
        return (from, to)
    }

    // MARK: Selection

    static let lassoCoverage = 0.8
    static let minSelectionSize = 24.0
    private static let imageSamples = 5

    /// Whether a lasso (flat `x, y` pairs) encloses a point, by the non-zero winding rule.
    static func isPointInLasso(_ lasso: [Double], bounds: CGRect, x: Double, y: Double) -> Bool {
        guard x >= bounds.minX, x <= bounds.maxX, y >= bounds.minY, y <= bounds.maxY else { return false }
        var winding = 0
        var i = 0
        while i + 1 < lasso.count {
            let ax = lasso[i], ay = lasso[i + 1]
            let next = i + 2 < lasso.count ? i + 2 : 0
            let bx = lasso[next], by = lasso[next + 1]
            let side = (bx - ax) * (y - ay) - (x - ax) * (by - ay)
            if ay <= y {
                if by > y, side > 0 { winding += 1 }
            } else if by <= y, side < 0 {
                winding -= 1
            }
            i += 2
        }
        return winding != 0
    }

    static func lassoBounds(_ lasso: [Double]) -> CGRect {
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        var i = 0
        while i + 1 < lasso.count {
            minX = min(minX, lasso[i]); maxX = max(maxX, lasso[i]); minY = min(minY, lasso[i + 1]); maxY = max(maxY, lasso[i + 1])
            i += 2
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Whether the lasso holds at least 80 % of the stroke's length, measured at the middle of each segment.
    static func isStrokeInLasso(_ stroke: InkStroke, lasso: [Double], bounds: CGRect) -> Bool {
        guard stroke.bounds.rect.intersects(bounds) else { return false }
        let points = stroke.points
        var total = 0.0, inside = 0.0
        var i = 0
        while i + 5 < points.count {
            let length = hypot(points[i + 3] - points[i], points[i + 4] - points[i + 1])
            if length > 0 {
                total += length
                if isPointInLasso(lasso, bounds: bounds, x: (points[i] + points[i + 3]) / 2, y: (points[i + 1] + points[i + 4]) / 2) {
                    inside += length
                }
            }
            i += 3
        }
        if total == 0 { return isPointInLasso(lasso, bounds: bounds, x: points[0], y: points[1]) }
        return inside >= total * lassoCoverage
    }

    /// Whether the lasso holds at least 80 % of a picture or a box as it is turned, sampled on a 5 by 5 grid.
    static func isInLasso(_ shape: InkTurnedRect, lasso: [Double], bounds: CGRect) -> Bool {
        guard shape.bounds.intersects(bounds) else { return false }
        let rect = shape.rect
        let transform = shape.transform
        var inside = 0
        for i in 0..<imageSamples {
            for j in 0..<imageSamples {
                let point = CGPoint(
                    x: rect.minX + (Double(i) + 0.5) * rect.width / Double(imageSamples),
                    y: rect.minY + (Double(j) + 0.5) * rect.height / Double(imageSamples)
                ).applying(transform)
                if isPointInLasso(lasso, bounds: bounds, x: point.x, y: point.y) { inside += 1 }
            }
        }
        return Double(inside) >= Double(imageSamples * imageSamples) * lassoCoverage
    }

    /// Moving, scaling and turning a selection: points go to `origin + turned(p - origin) * scale + offset`.
    struct Transform: Equatable {
        var origin = CGPoint.zero
        var scale = 1.0
        /// Degrees, clockwise, around `origin`.
        var rotation = 0.0
        var dx = 0.0
        var dy = 0.0

        static func move(_ dx: Double, _ dy: Double) -> Transform { Transform(dx: dx, dy: dy) }

        var isIdentity: Bool { scale == 1 && rotation == 0 && dx == 0 && dy == 0 }
        func point(_ point: CGPoint) -> CGPoint {
            let x = point.x - origin.x
            let y = point.y - origin.y
            guard rotation != 0 else { return CGPoint(x: origin.x + x * scale + dx, y: origin.y + y * scale + dy) }
            let c = cos(rotation * .pi / 180)
            let s = sin(rotation * .pi / 180)
            return CGPoint(x: origin.x + (x * c - y * s) * scale + dx, y: origin.y + (x * s + y * c) * scale + dy)
        }
        /// The corners of a rectangle once moved, from its top left clockwise.
        func corners(_ rect: CGRect) -> [CGPoint] {
            [
                CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
            ].map(point)
        }
        /// A width of ink scaled, to two decimals, within what a note can hold.
        func size(_ size: Double) -> Double {
            scale == 1 ? size : min(InkFormat.maxStrokeSize, max(0.01, (size * scale * 100).rounded() / 100))
        }
    }

    /// The corner of a selection dragged to resize it.
    enum Corner: CaseIterable { case topLeft, topRight, bottomRight, bottomLeft }

    /// Resizing `bounds` by dragging `corner` to a point: the opposite corner stays, the proportions are kept, the
    /// corner follows the point along the diagonal, and the longer side keeps at least 24 (`getResizeTransform`).
    static func resizeTransform(_ bounds: CGRect, corner: Corner, to point: CGPoint) -> Transform {
        let isWest = corner == .topLeft || corner == .bottomLeft
        let isNorth = corner == .topLeft || corner == .topRight
        let anchorX = isWest ? bounds.maxX : bounds.minX
        let anchorY = isNorth ? bounds.maxY : bounds.minY
        let diagonalX = (isWest ? bounds.minX : bounds.maxX) - anchorX
        let diagonalY = (isNorth ? bounds.minY : bounds.maxY) - anchorY
        let lengthSquared = diagonalX * diagonalX + diagonalY * diagonalY
        let longest = max(abs(diagonalX), abs(diagonalY))
        let smallest = longest > 0 ? min(1, minSelectionSize / longest) : 1
        let projected = lengthSquared > 0 ? ((point.x - anchorX) * diagonalX + (point.y - anchorY) * diagonalY) / lengthSquared : 1
        return Transform(origin: CGPoint(x: anchorX, y: anchorY), scale: max(smallest, projected))
    }

    /// A turn this near to a multiple of `turnSnapStep` is made one, in degrees.
    static let turnSnapReach = 3.0
    static let turnSnapStep = 45.0

    /// Turning `bounds` around its middle by the angle between where the drag began and `point`. Near an eighth of a
    /// turn, counted from upright for something already turned by `base`, it stops exactly there: a finger has no
    /// Shift key to ask Trilium's steps with.
    static func rotateTransform(_ bounds: CGRect, from start: CGPoint, to point: CGPoint, base: Double = 0) -> (transform: Transform, isSnapped: Bool) {
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        let turn = atan2(point.y - middle.y, point.x - middle.x) - atan2(start.y - middle.y, start.x - middle.x)
        var rotation = InkTurnedRect.normalized(turn * 180 / .pi)
        let nearest = ((base + rotation) / turnSnapStep).rounded() * turnSnapStep
        let isSnapped = abs(base + rotation - nearest) <= turnSnapReach
        if isSnapped { rotation = InkTurnedRect.normalized(nearest - base) }
        return (Transform(origin: middle, rotation: rotation), isSnapped)
    }
}
