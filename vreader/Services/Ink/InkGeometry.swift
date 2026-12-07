// Purpose: Pure geometry for translucent highlighter ink annotations:
// coordinate normalization/denormalization (`0...10000`), Ramer–Douglas–Peucker
// stroke simplification, exact §6 aspect-preserving centered reflow transform,
// eraser hit-testing under the reflow transform, and Readium content box sizing.
//
// @coordinates-with: InkModels.swift, InkDrawingSession.swift, InkOverlayView.swift

import Foundation
import CoreGraphics
import SwiftUI

/// Coordinate conversion, simplification, reflow transform, and hit-testing for ink strokes.
enum InkGeometry {

    // MARK: - Normalization (`0...10000`)

    /// Normalizes a point in content-box coordinates (`0...width`, `0...height`)
    /// into fixed-precision integer coordinates `0...10000` (clamped).
    static func normalize(_ point: CGPoint, in contentBoxSize: CGSize) -> InkPoint {
        guard contentBoxSize.width > 0, contentBoxSize.height > 0 else {
            return InkPoint(x: 0, y: 0)
        }
        let rawX = point.x.isFinite ? Double(point.x) / Double(contentBoxSize.width) : 0.0
        let rawY = point.y.isFinite ? Double(point.y) / Double(contentBoxSize.height) : 0.0
        let clampedX = min(max(rawX, 0.0), 1.0)
        let clampedY = min(max(rawY, 0.0), 1.0)
        let ix = Int((clampedX * Double(InkConstants.coordinateMax)).rounded())
        let iy = Int((clampedY * Double(InkConstants.coordinateMax)).rounded())
        return InkPoint(x: ix, y: iy)
    }

    /// Denormalizes an integer `0...10000` point directly into `contentBoxSize`.
    static func denormalize(_ point: InkPoint, in contentBoxSize: CGSize) -> CGPoint {
        let scale = Double(InkConstants.coordinateMax)
        return CGPoint(
            x: (Double(point.x) / scale) * Double(contentBoxSize.width),
            y: (Double(point.y) / scale) * Double(contentBoxSize.height)
        )
    }
}

/// Exact §6 aspect-preserving uniform scale transform centered in the current content box.
///
/// Given authored `A_s = layout.aspectRatio`, current content box `(W_c, H_c)`, and
/// normalized stroke width `width`:
/// - `W_r = min(W_c, H_c * A_s)`
/// - `H_r = W_r / A_s`
/// - `dx = (W_c - W_r) / 2`
/// - `dy = (H_c - H_r) / 2`
/// - `px = dx + (x / 10000) * W_r`, `py = dy + (y / 10000) * H_r`
/// - `stroke_px = width * W_r`
struct InkReflowTransform: Equatable, Sendable {
    let authoredAspectRatio: Double
    let contentBoxSize: CGSize
    let renderedWidth: Double
    let renderedHeight: Double
    let offsetX: Double
    let offsetY: Double
    let strokePx: Double

    init(
        authoredAspectRatio: Double,
        contentBoxSize: CGSize,
        normalizedWidth: Double
    ) {
        let safeAspect = (authoredAspectRatio.isFinite && authoredAspectRatio > 0) ? authoredAspectRatio : 1.0
        let wc = max(0.0, Double(contentBoxSize.width))
        let hc = max(0.0, Double(contentBoxSize.height))
        let wr = min(wc, hc * safeAspect)
        let hr = wr / safeAspect
        self.authoredAspectRatio = safeAspect
        self.contentBoxSize = contentBoxSize
        self.renderedWidth = wr
        self.renderedHeight = hr
        self.offsetX = (wc - wr) / 2.0
        self.offsetY = (hc - hr) / 2.0
        self.strokePx = normalizedWidth * wr
    }

    init(layout: InkLayout, contentBoxSize: CGSize, normalizedWidth: Double) {
        self.init(
            authoredAspectRatio: layout.aspectRatio,
            contentBoxSize: contentBoxSize,
            normalizedWidth: normalizedWidth
        )
    }

    /// Maps a normalized `0...10000` point into rendered content-box coordinates.
    func map(_ point: InkPoint) -> CGPoint {
        let scale = Double(InkConstants.coordinateMax)
        return CGPoint(
            x: offsetX + (Double(point.x) / scale) * renderedWidth,
            y: offsetY + (Double(point.y) / scale) * renderedHeight
        )
    }

    /// Maps an entire stroke into rendered content-box coordinates.
    func map(_ stroke: InkStroke) -> [CGPoint] {
        stroke.points.map { map($0) }
    }

    /// Inverse maps a rendered content-box point back into floating-point `0...10000` space.
    func inverseMap(_ point: CGPoint) -> CGPoint? {
        guard renderedWidth > 0, renderedHeight > 0 else { return nil }
        let scale = Double(InkConstants.coordinateMax)
        return CGPoint(
            x: ((Double(point.x) - offsetX) / renderedWidth) * scale,
            y: ((Double(point.y) - offsetY) / renderedHeight) * scale
        )
    }
}

/// Ramer–Douglas–Peucker stroke simplification and budget compaction in normalized space.
enum InkStrokeSimplifier {

    /// Simplifies a raw sequence of normalized points while preserving endpoints
    /// and staying within the §5 point budget.
    static func simplify(
        _ rawPoints: [InkPoint],
        epsilon: Double = 25.0,
        maxPoints: Int = InkConstants.maxPointsPerRecord
    ) -> [InkPoint] {
        let deduped = removeConsecutiveDuplicates(rawPoints)
        guard deduped.count > 2 else { return deduped }

        var simplified = rdp(deduped, epsilon: max(0.0, epsilon))
        if simplified.count > maxPoints {
            var currentEpsilon = max(epsilon, 25.0)
            while simplified.count > maxPoints && currentEpsilon < 5_000.0 {
                currentEpsilon *= 1.5
                simplified = rdp(deduped, epsilon: currentEpsilon)
            }
            if simplified.count > maxPoints {
                simplified = uniformResample(simplified, maxPoints: maxPoints)
            }
        }
        return simplified
    }

    private static func removeConsecutiveDuplicates(_ points: [InkPoint]) -> [InkPoint] {
        var result: [InkPoint] = []
        result.reserveCapacity(points.count)
        for p in points {
            if result.last != p {
                result.append(p)
            }
        }
        return result
    }

    private static func rdp(_ points: [InkPoint], epsilon: Double) -> [InkPoint] {
        guard points.count > 2 else { return points }

        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true

        // Iterative stack avoids deep recursion on long drags.
        var stack: [(Int, Int)] = [(0, points.count - 1)]
        while let (start, end) = stack.popLast() {
            guard end - start > 1 else { continue }
            var maxDist = -1.0
            var splitIndex = start
            let a = points[start]
            let b = points[end]
            for i in (start + 1)..<end {
                let d = perpendicularDistance(point: points[i], lineStart: a, lineEnd: b)
                if d > maxDist {
                    maxDist = d
                    splitIndex = i
                }
            }
            if maxDist > epsilon {
                keep[splitIndex] = true
                stack.append((start, splitIndex))
                stack.append((splitIndex, end))
            }
        }

        var result: [InkPoint] = []
        result.reserveCapacity(points.count)
        for i in 0..<points.count where keep[i] {
            result.append(points[i])
        }
        return result
    }

    private static func perpendicularDistance(
        point p: InkPoint,
        lineStart a: InkPoint,
        lineEnd b: InkPoint
    ) -> Double {
        let dx = Double(b.x - a.x)
        let dy = Double(b.y - a.y)
        let lenSq = dx * dx + dy * dy
        if lenSq == 0 {
            return hypot(Double(p.x - a.x), Double(p.y - a.y))
        }
        let t = max(0.0, min(1.0, (Double(p.x - a.x) * dx + Double(p.y - a.y) * dy) / lenSq))
        let projX = Double(a.x) + t * dx
        let projY = Double(a.y) + t * dy
        return hypot(Double(p.x) - projX, Double(p.y) - projY)
    }

    private static func uniformResample(_ points: [InkPoint], maxPoints: Int) -> [InkPoint] {
        guard maxPoints >= 2, points.count > maxPoints else {
            return Array(points.prefix(max(1, maxPoints)))
        }
        var result: [InkPoint] = []
        result.reserveCapacity(maxPoints)
        let lastIndex = points.count - 1
        for i in 0..<maxPoints {
            let idx = Int((Double(i) * Double(lastIndex) / Double(maxPoints - 1)).rounded())
            result.append(points[min(idx, lastIndex)])
        }
        return result
    }
}

/// Eraser hit-testing evaluated in the rendered content-box space under `InkReflowTransform` (§6).
enum InkEraserHitTester {

    /// Default extra touch tolerance (points) around the rendered stroke width.
    static let defaultTouchPaddingPx: Double = 8.0

    /// Returns true if a single tap `point` in rendered content-box coordinates hits `stroke`.
    static func hits(
        stroke: InkStroke,
        at point: CGPoint,
        transform: InkReflowTransform,
        extraTolerancePx: Double = defaultTouchPaddingPx
    ) -> Bool {
        let rendered = transform.map(stroke)
        guard !rendered.isEmpty else { return false }
        let threshold = (transform.strokePx / 2.0) + max(0.0, extraTolerancePx)
        if rendered.count == 1 {
            return distance(point, rendered[0]) <= threshold
        }
        for i in 0..<(rendered.count - 1) {
            if pointToSegmentDistance(point: point, segA: rendered[i], segB: rendered[i + 1]) <= threshold {
                return true
            }
        }
        return false
    }

    /// Returns true if an eraser drag segment `(from, to)` in rendered content-box coordinates hits `stroke`.
    static func hits(
        stroke: InkStroke,
        segmentFrom a: CGPoint,
        to b: CGPoint,
        transform: InkReflowTransform,
        extraTolerancePx: Double = defaultTouchPaddingPx
    ) -> Bool {
        let rendered = transform.map(stroke)
        guard !rendered.isEmpty else { return false }
        let threshold = (transform.strokePx / 2.0) + max(0.0, extraTolerancePx)
        if rendered.count == 1 {
            return pointToSegmentDistance(point: rendered[0], segA: a, segB: b) <= threshold
        }
        for i in 0..<(rendered.count - 1) {
            if segmentToSegmentDistance(a1: a, a2: b, b1: rendered[i], b2: rendered[i + 1]) <= threshold {
                return true
            }
        }
        return false
    }

    /// Returns indices of all strokes in `strokes` hit by the eraser drag segment `(from, to)`.
    static func hitStrokeIndices(
        in strokes: [InkStroke],
        segmentFrom a: CGPoint,
        to b: CGPoint,
        transform: InkReflowTransform,
        extraTolerancePx: Double = defaultTouchPaddingPx
    ) -> IndexSet {
        var indices = IndexSet()
        for (idx, stroke) in strokes.enumerated() {
            if hits(stroke: stroke, segmentFrom: a, to: b, transform: transform, extraTolerancePx: extraTolerancePx) {
                indices.insert(idx)
            }
        }
        return indices
    }

    private static func distance(_ p1: CGPoint, _ p2: CGPoint) -> Double {
        hypot(Double(p1.x - p2.x), Double(p1.y - p2.y))
    }

    private static func pointToSegmentDistance(point p: CGPoint, segA a: CGPoint, segB b: CGPoint) -> Double {
        let dx = Double(b.x - a.x)
        let dy = Double(b.y - a.y)
        let lenSq = dx * dx + dy * dy
        if lenSq == 0 {
            return distance(p, a)
        }
        let t = max(0.0, min(1.0, (Double(p.x - a.x) * dx + Double(p.y - a.y) * dy) / lenSq))
        let proj = CGPoint(x: Double(a.x) + t * dx, y: Double(a.y) + t * dy)
        return distance(p, proj)
    }

    private static func segmentToSegmentDistance(
        a1: CGPoint, a2: CGPoint,
        b1: CGPoint, b2: CGPoint
    ) -> Double {
        if segmentsIntersect(a1: a1, a2: a2, b1: b1, b2: b2) {
            return 0.0
        }
        return min(
            pointToSegmentDistance(point: a1, segA: b1, segB: b2),
            pointToSegmentDistance(point: a2, segA: b1, segB: b2),
            pointToSegmentDistance(point: b1, segA: a1, segB: a2),
            pointToSegmentDistance(point: b2, segA: a1, segB: a2)
        )
    }

    private static func segmentsIntersect(
        a1: CGPoint, a2: CGPoint,
        b1: CGPoint, b2: CGPoint
    ) -> Bool {
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
            Double(a.x - o.x) * Double(b.y - o.y) - Double(a.y - o.y) * Double(b.x - o.x)
        }
        func onSegment(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> Bool {
            q.x <= max(p.x, r.x) && q.x >= min(p.x, r.x) &&
            q.y <= max(p.y, r.y) && q.y >= min(p.y, r.y)
        }
        let d1 = cross(b1, b2, a1)
        let d2 = cross(b1, b2, a2)
        let d3 = cross(a1, a2, b1)
        let d4 = cross(a1, a2, b2)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) &&
           ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) {
            return true
        }
        if d1 == 0 && onSegment(b1, a1, b2) { return true }
        if d2 == 0 && onSegment(b1, a2, b2) { return true }
        if d3 == 0 && onSegment(a1, b1, a2) { return true }
        if d4 == 0 && onSegment(a1, b2, a2) { return true }
        return false
    }
}

/// Computes the Readium page content box rect (excluding page margins) in container coordinates.
enum InkContentBoxCalculator {
    static func contentBox(
        in containerSize: CGSize,
        safeAreaInsets: EdgeInsets,
        isCompactHeight: Bool,
        isCompactWidth: Bool,
        lineFitExtra: CGFloat = 0,
        pageMarginsFactor: Double = 1.0
    ) -> CGRect {
        let vertical = ReaderMarginInfo.contentInsets(
            isCompactHeight: isCompactHeight,
            safeTop: safeAreaInsets.top,
            safeBottom: safeAreaInsets.bottom
        )
        let top = vertical.top + max(0, lineFitExtra)
        let bottom = vertical.bottom + max(0, lineFitExtra)
        let baseGutter: CGFloat = isCompactWidth ? 20.0 : 40.0
        let horizontalGutter = baseGutter * CGFloat(max(0.0, pageMarginsFactor))
        let left = safeAreaInsets.leading + horizontalGutter
        let right = safeAreaInsets.trailing + horizontalGutter
        let width = max(1.0, containerSize.width - left - right)
        let height = max(1.0, containerSize.height - top - bottom)
        return CGRect(x: left, y: top, width: width, height: height)
    }
}
