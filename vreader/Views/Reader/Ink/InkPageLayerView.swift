// Purpose: Read-only ink rendering hosted inside Readium's navigator view
// (task 0026), so page-turn transitions slide the ink with the page text.
// Draws exactly what the host overlay used to draw: the page's committed ink
// plus the live in-progress stroke, in one canvas, with the same content box.
// Touches pass through; the host's draw-mode overlay still captures strokes.
//
// @coordinates-with: InkPageLayerModel.swift, InkOverlayView.swift,
//   ReadiumReaderCoordinator+InkLayer.swift

import SwiftUI

struct InkPageLayerView: View {
    let model: InkPageLayerModel

    var body: some View {
        if let session = model.session {
            let visible = model.visibleInk()
            InkOverlayView(
                contentBox: model.contentBox,
                ownRecords: visible.own,
                teammateRecords: visible.teammate,
                inProgressPoints: session.inProgressPoints,
                activeColor: session.selectedColor,
                activeOpacity: session.opacity,
                activeNormalizedWidth: session.normalizedWidth,
                isDarkTheme: model.isDarkTheme,
                lowLightFactor: model.lowLightFactor,
                isDrawModeActive: false,
                tool: session.tool,
                onDragChanged: { _ in },
                onDragEnded: { _ in }
            )
            .ignoresSafeArea()
            .accessibilityHidden(true)
        }
    }
}
