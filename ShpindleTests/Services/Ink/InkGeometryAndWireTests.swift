// Purpose: Unit tests for ink coordinate normalization/denormalization,
// Ramer–Douglas–Peucker simplification, §5 wire JSON encoding/decoding,
// §6 exact aspect-preserving centered reflow transform (concrete fixture),
// and eraser hit-testing under the transform (task 0023).

import Foundation
import CoreGraphics
import SwiftUI
import Testing
@testable import Shpindle

@Suite("Ink geometry, reflow transform, and wire encoding (task 0023)")
struct InkGeometryAndWireTests {

    @Test("Ink content box matches navigator vertical insets")
    func inkContentBoxUsesOnlyLineFitVerticalInsets() {
        let box = InkContentBoxCalculator.contentBox(
            in: CGSize(width: 400, height: 800),
            safeAreaInsets: EdgeInsets(top: 59, leading: 8, bottom: 34, trailing: 8),
            isCompactWidth: true,
            lineFitExtra: 7,
            pageMarginsFactor: 1
        )
        #expect(box.minY == 0)
        #expect(box.maxY == 786)
        #expect(box.minX == 28)
        #expect(box.maxX == 372)
    }

    // MARK: - Coordinate Normalization / Denormalization

    @Test("Normalize and denormalize round-trip across bounds with clamping")
    func normalizeDenormalizeRoundTripAndClamping() {
        let box = CGSize(width: 400, height: 800)

        let topLeft = InkGeometry.normalize(CGPoint(x: 0, y: 0), in: box)
        #expect(topLeft == InkPoint(x: 0, y: 0))

        let center = InkGeometry.normalize(CGPoint(x: 200, y: 400), in: box)
        #expect(center == InkPoint(x: 5000, y: 5000))
        let backCenter = InkGeometry.denormalize(center, in: box)
        #expect(abs(backCenter.x - 200) < 0.01)
        #expect(abs(backCenter.y - 400) < 0.01)

        let bottomRight = InkGeometry.normalize(CGPoint(x: 400, y: 800), in: box)
        #expect(bottomRight == InkPoint(x: 10_000, y: 10_000))

        // Out-of-bounds and non-finite coordinates clamp cleanly to [0, 10000].
        #expect(InkGeometry.normalize(CGPoint(x: -50, y: -10), in: box) == InkPoint(x: 0, y: 0))
        #expect(InkGeometry.normalize(CGPoint(x: 999, y: 1200), in: box) == InkPoint(x: 10_000, y: 10_000))
        #expect(InkGeometry.normalize(CGPoint(x: CGFloat.nan, y: CGFloat.infinity), in: box) == InkPoint(x: 0, y: 0))
    }

    // MARK: - Stroke Simplification

    @Test("RDP simplification removes collinear noise while keeping endpoints and corners")
    func strokeSimplificationPreservesShapeAndReducesPoints() {
        // Horizontal line with 100 noisy points ±5 units, then a 90-degree turn downward.
        var raw: [InkPoint] = []
        for i in 0...100 {
            raw.append(InkPoint(x: i * 50, y: 2000 + (i % 2 == 0 ? 3 : -3)))
        }
        for i in 1...100 {
            raw.append(InkPoint(x: 5000 + (i % 2 == 0 ? 3 : -3), y: 2000 + i * 50))
        }
        let simplified = InkStrokeSimplifier.simplify(raw, epsilon: 25.0)
        #expect(simplified.count <= 5)
        #expect(simplified.first == raw.first)
        #expect(simplified.last == raw.last)
        // Corner near (5000, 2000) is preserved.
        let hasCorner = simplified.contains { (point: InkPoint) -> Bool in
            let dx: Int = abs(point.x - 5000)
            let dy: Int = abs(point.y - 2000)
            return dx <= 50 && dy <= 50
        }
        #expect(hasCorner)
    }

    @Test("Simplification preserves single-point tap strokes and enforces maxPoints")
    func strokeSimplificationEdgeCases() {
        let single = [InkPoint(x: 1234, y: 5678)]
        #expect(InkStrokeSimplifier.simplify(single) == single)

        let dupes = [InkPoint(x: 100, y: 200), InkPoint(x: 100, y: 200), InkPoint(x: 100, y: 200)]
        #expect(InkStrokeSimplifier.simplify(dupes) == [InkPoint(x: 100, y: 200)])

        // Zig-zag with 5000 sharp peaks must be compacted under 4000 points.
        let dense = (0..<5000).map { i in
            InkPoint(x: (i * 2) % 10_000, y: i % 2 == 0 ? 1000 : 9000)
        }
        let compacted = InkStrokeSimplifier.simplify(dense, epsilon: 1.0, maxPoints: 4000)
        #expect(compacted.count <= 4000)
        #expect(compacted.count >= 2)
    }

    // MARK: - Wire JSON Encoding / Decoding (§5)

    @Test("Strokes encode as compact flat integer arrays and round-trip cleanly")
    func strokesWireRoundTrip() throws {
        let s1 = try InkStroke(flatCoordinates: [1200, 3400, 1280, 3415, 2400, 3420])
        let s2 = try InkStroke(flatCoordinates: [5000, 5000])
        let data = try InkPayloadValidator.validateStrokes([s1, s2])
        let jsonString = try #require(String(data: data, encoding: .utf8))
        #expect(jsonString == "[[1200,3400,1280,3415,2400,3420],[5000,5000]]")

        let decoded = try JSONDecoder().decode([InkStroke].self, from: data)
        #expect(decoded == [s1, s2])
    }

    @Test("Wire decoder rejects invalid strokes (empty, odd, out-of-range, booleans, floats)")
    func strokesWireValidationRejectsInvalidInputs() {
        let invalidPayloads = [
            "[]", // empty stroke
            "[100]", // odd count
            "[100,200,300]", // odd count
            "[-1,500]", // below 0
            "[10001,500]", // above 10000
            "[true,500]", // boolean
            "[100.5,500]", // float
        ]
        for json in invalidPayloads {
            let data = Data(json.utf8)
            #expect(throws: (any Error).self) {
                _ = try JSONDecoder().decode(InkStroke.self, from: data)
            }
        }
        #expect(throws: InkValidationError.emptyStrokes) {
            _ = try InkPayloadValidator.validateStrokes([])
        }
    }

    @Test("Point budget accepts 4000 points and rejects 4001 points")
    func strokesPointBudgetBoundary() throws {
        let maxPoints = (0..<4000).map { InkPoint(x: $0, y: $0) }
        let atLimit = try InkStroke(points: maxPoints)
        let encoded = try InkPayloadValidator.validateStrokes([atLimit])
        #expect(encoded.count <= InkConstants.maxStrokesJSONBytes)

        let overLimit = try InkStroke(points: maxPoints + [InkPoint(x: 1, y: 1)])
        #expect(throws: InkValidationError.pointBudgetExceeded(4001)) {
            _ = try InkPayloadValidator.validateStrokes([overLimit])
        }
    }

    @Test("InkLayout encodes exact snake_case keys and rejects unknown keys")
    func layoutWireEncodingAndUnknownKeyRejection() throws {
        let layout = try InkLayout(aspectRatio: 0.65, fontSize: 18.0, layoutId: "readium-epub-paginated-v1")
        let data = try JSONEncoder().encode(layout)
        let decoded = try JSONDecoder().decode(InkLayout.self, from: data)
        #expect(decoded == layout)

        let withExtra = Data(#"{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1","extra":1}"#.utf8)
        #expect(throws: InkValidationError.unknownLayoutField("extra")) {
            _ = try JSONDecoder().decode(InkLayout.self, from: withExtra)
        }

        #expect(throws: (any Error).self) {
            _ = try InkLayout(aspectRatio: 0.05, fontSize: 18.0)
        }
        #expect(throws: (any Error).self) {
            _ = try InkLayout(aspectRatio: 0.65, fontSize: 0)
        }
    }

    // MARK: - Exact Reflow Transform (§6 Concrete Fixture)

    @Test("Concrete rotation/reflow fixture: A_s=0.6, width=0.03, W_c=600, H_c=300")
    func concreteRotationReflowFixture() throws {
        let layout = try InkLayout(aspectRatio: 0.6, fontSize: 18.0)
        let transform = InkReflowTransform(
            layout: layout,
            contentBoxSize: CGSize(width: 600, height: 300),
            normalizedWidth: 0.03
        )

        #expect(abs(transform.renderedWidth - 180.0) < 1e-6)
        #expect(abs(transform.renderedHeight - 300.0) < 1e-6)
        #expect(abs(transform.offsetX - 210.0) < 1e-6)
        #expect(abs(transform.offsetY - 0.0) < 1e-6)
        #expect(abs(transform.strokePx - 5.4) < 1e-6)

        let p0 = transform.map(InkPoint(x: 0, y: 0))
        #expect(abs(p0.x - 210.0) < 1e-6)
        #expect(abs(p0.y - 0.0) < 1e-6)

        let pMid = transform.map(InkPoint(x: 5000, y: 5000))
        #expect(abs(pMid.x - 300.0) < 1e-6)
        #expect(abs(pMid.y - 150.0) < 1e-6)

        let pEnd = transform.map(InkPoint(x: 10_000, y: 10_000))
        #expect(abs(pEnd.x - 390.0) < 1e-6)
        #expect(abs(pEnd.y - 300.0) < 1e-6)

        // Eraser hit-testing under the reflow transform uses rendered coords and stroke_px.
        let diagonal = try InkStroke(flatCoordinates: [0, 0, 10_000, 10_000])
        // Center of rendered stroke is (300, 150) → HIT.
        #expect(InkEraserHitTester.hits(stroke: diagonal, at: CGPoint(x: 300, y: 150), transform: transform, extraTolerancePx: 0))
        // Within stroke_px/2 (2.7pt) perpendicular distance → HIT.
        #expect(InkEraserHitTester.hits(stroke: diagonal, at: CGPoint(x: 301.5, y: 150), transform: transform, extraTolerancePx: 0))
        // Unshifted left margin point (50, 150) outside rendered box → MISS.
        #expect(!InkEraserHitTester.hits(stroke: diagonal, at: CGPoint(x: 50, y: 150), transform: transform, extraTolerancePx: 0))
    }

    @Test("Matching aspect ratio reduces reflow transform to direct content box mapping")
    func matchingAspectRatioReducesToDirectMapping() throws {
        let layout = try InkLayout(aspectRatio: 0.5, fontSize: 18.0)
        let transform = InkReflowTransform(
            layout: layout,
            contentBoxSize: CGSize(width: 300, height: 600),
            normalizedWidth: 0.03
        )
        #expect(abs(transform.renderedWidth - 300.0) < 1e-6)
        #expect(abs(transform.renderedHeight - 600.0) < 1e-6)
        #expect(abs(transform.offsetX - 0.0) < 1e-6)
        #expect(abs(transform.offsetY - 0.0) < 1e-6)
        #expect(abs(transform.strokePx - 9.0) < 1e-6)
    }
}
