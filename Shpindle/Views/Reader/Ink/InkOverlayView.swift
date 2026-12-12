// Purpose: Format-agnostic translucent highlighter ink overlay (`SwiftUI Canvas`)
// rendered over the reader page content box (task 0023 §2).
//
// Rendering contract:
// - Each `ink` record (and the live in-progress stroke) composites inside its
//   own transparency layer (`context.drawLayer`) at uniform `record.opacity`
//   (default 0.35), with rounded line caps and joins, so a single stroke never
//   opaquely darkens where it crosses itself.
// - Light/sepia themes use `.multiply` blend mode so underlying black text
//   stays crisp; dark-family themes use `.normal` so bright highlighter hues
//   remain visible over dark backgrounds.
// - All stored strokes map through the exact §6 `InkReflowTransform`.
// - When `isDrawModeActive` is false, the overlay is non-interactive
//   (`.allowsHitTesting(false)`). When true, it intercepts all single-finger
//   drags/taps across the full page so page turns, text selection, and link
//   taps are completely disabled.
//
// @coordinates-with: InkModels.swift, InkGeometry.swift, InkDrawingSession.swift,
//   InkDrawToolbarView.swift, ReadiumEPUBHost+Ink.swift

import SwiftUI

/// Format-agnostic translucent ink rendering + touch capture overlay.
struct InkOverlayView: View {
    let contentBox: CGRect
    let ownRecords: [InkAnnotationRecord]
    let teammateRecords: [TeammateInkAnnotationRecord]
    let inProgressPoints: [InkPoint]
    let activeColor: InkHighlightColor
    let activeOpacity: Double
    let activeNormalizedWidth: Double
    let isDarkTheme: Bool
    /// Task 0157: `LowLight.factor` for the stroke colours (1 = none). Display only.
    var lowLightFactor: Double = 1
    let isDrawModeActive: Bool
    let tool: InkTool
    /// True from touch down until the finger lifts or the touch is cancelled.
    var onTouchActiveChanged: (Bool) -> Void = { _ in }
    let onDragChanged: (CGPoint) -> Void
    let onDragEnded: (CGPoint) -> Void

    /// SwiftUI resets this on end and on cancel; `onEnded` skips cancels.
    @GestureState private var isTouching = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            inkCanvas
                .frame(width: contentBox.width, height: contentBox.height)
                .offset(x: contentBox.minX, y: contentBox.minY)
                .allowsHitTesting(false)

            if isDrawModeActive {
                // Full-screen touch catcher prevents margin taps/swipes from turning pages.
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(drawGesture)
                    .accessibilityIdentifier("inkDrawCanvas")
                    .accessibilityLabel(tool == .eraser ? "Ink eraser canvas" : "Ink drawing canvas")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(isDrawModeActive)
        .onChange(of: isTouching) { _, touching in onTouchActiveChanged(touching) }
        .onChange(of: isDrawModeActive) { _, _ in onTouchActiveChanged(false) }
    }

    private var inkCanvas: some View {
        Canvas { context, size in
            let blend: GraphicsContext.BlendMode = isDarkTheme ? .normal : .multiply

            // Render read-only teammate ink first, then caller's own ink on top.
            for record in teammateRecords {
                drawRecord(
                    strokes: record.strokes,
                    colorName: record.color,
                    opacity: record.opacity,
                    normalizedWidth: record.width,
                    layout: record.layout,
                    in: size,
                    context: &context,
                    blendMode: blend
                )
            }

            for record in ownRecords {
                drawRecord(
                    strokes: record.strokes,
                    colorName: record.color,
                    opacity: record.opacity,
                    normalizedWidth: record.width,
                    layout: record.layout,
                    in: size,
                    context: &context,
                    blendMode: blend
                )
            }

            if !inProgressPoints.isEmpty {
                let strokePx = max(1.0, activeNormalizedWidth * Double(size.width))
                let pts = inProgressPoints.map { InkGeometry.denormalize($0, in: size) }
                drawLayerStrokes(
                    [pts],
                    color: InkHighlightColor.swiftUIColor(for: activeColor.rawValue, lowLightFactor: lowLightFactor),
                    opacity: activeOpacity,
                    strokeWidth: strokePx,
                    context: &context,
                    blendMode: blend
                )
            }
        }
    }

    private var drawGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($isTouching) { _, state, _ in state = true }
            .onChanged { value in
                let local = CGPoint(
                    x: value.location.x - contentBox.minX,
                    y: value.location.y - contentBox.minY
                )
                onDragChanged(local)
            }
            .onEnded { value in
                let local = CGPoint(
                    x: value.location.x - contentBox.minX,
                    y: value.location.y - contentBox.minY
                )
                onDragEnded(local)
            }
    }

    private func drawRecord(
        strokes: [InkStroke],
        colorName: String,
        opacity: Double,
        normalizedWidth: Double,
        layout: InkLayout,
        in size: CGSize,
        context: inout GraphicsContext,
        blendMode: GraphicsContext.BlendMode
    ) {
        guard !strokes.isEmpty, size.width > 0, size.height > 0 else { return }
        let transform = InkReflowTransform(
            layout: layout,
            contentBoxSize: size,
            normalizedWidth: normalizedWidth
        )
        let mapped = strokes.map { transform.map($0) }
        drawLayerStrokes(
            mapped,
            color: InkHighlightColor.swiftUIColor(for: colorName, lowLightFactor: lowLightFactor),
            opacity: opacity,
            strokeWidth: max(1.0, transform.strokePx),
            context: &context,
            blendMode: blendMode
        )
    }

    /// Draws all strokes of one group inside a transparency layer at full alpha
    /// and composites the layer at uniform `opacity` — preventing self-overlap darkening.
    private func drawLayerStrokes(
        _ strokes: [[CGPoint]],
        color: Color,
        opacity: Double,
        strokeWidth: Double,
        context: inout GraphicsContext,
        blendMode: GraphicsContext.BlendMode
    ) {
        var layerCtx = context
        layerCtx.opacity = opacity
        layerCtx.blendMode = blendMode
        let style = StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round)

        layerCtx.drawLayer { ctx in
            for points in strokes where !points.isEmpty {
                if points.count == 1 {
                    let radius = strokeWidth / 2.0
                    let rect = CGRect(
                        x: points[0].x - radius,
                        y: points[0].y - radius,
                        width: strokeWidth,
                        height: strokeWidth
                    )
                    ctx.fill(Path(ellipseIn: rect), with: .color(color))
                } else {
                    let path = smoothPath(through: points)
                    ctx.stroke(path, with: .color(color), style: style)
                }
            }
        }
    }

    private func smoothPath(through points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }
        for i in 1..<(points.count - 1) {
            let mid = CGPoint(
                x: (points[i].x + points[i + 1].x) / 2.0,
                y: (points[i].y + points[i + 1].y) / 2.0
            )
            path.addQuadCurve(to: mid, control: points[i])
        }
        if let last = points.last {
            path.addLine(to: last)
        }
        return path
    }
}
