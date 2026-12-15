// Purpose: Task 0223 — the Annotations list marks where you are and keeps what is
// ahead of you (spoilers) behind one row until you ask.
//
// Rows before the marker are read; rows after it are "ahead". The ahead rows are not
// built at all while hidden, so their text is neither drawn nor in the accessibility
// tree. `showAhead` is sheet @State: it starts hidden every time the sheet opens.
//
// @coordinates-with: HighlightsSheet.swift, HighlightsSheet+Bookmarks.swift,
//   AnnotationReadingSplit.swift

import SwiftUI

extension HighlightsSheet {

    var readingSplit: AnnotationReadingSplit {
        AnnotationReadingSplit(
            current: currentLocator, visible: currentVisibleRange, spineHrefs: spineHrefs)
    }

    /// Read rows, the marker, then the ahead rows behind their toggle. With no place
    /// yet the list is just `content(all, false)`.
    @ViewBuilder
    func positioned<T: Identifiable, Content: View>(
        _ items: [T],
        spot: @escaping (T) -> AnnotationSpot,
        @ViewBuilder content: @escaping ([T], Bool) -> Content
    ) -> some View {
        let reading = readingSplit
        if reading.hasPosition {
            let parts = reading.split(items, spot: spot)
            VStack(spacing: 0) {
                content(parts.read, false)
                youAreHereMarker
                if !parts.ahead.isEmpty {
                    aheadToggle(count: parts.ahead.count)
                    if showAhead { content(parts.ahead, true) }
                }
            }
        } else {
            content(items, false)
        }
    }

    var youAreHereMarker: some View {
        HStack(spacing: 10) {
            Rectangle().fill(Color(theme.accentColor)).frame(height: 1)
            Text("You are here")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(theme.accentColor))
                .fixedSize()
            Rectangle().fill(Color(theme.accentColor)).frame(height: 1)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("You are here. Annotations above are behind you; below are ahead.")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("annotationsYouAreHere")
    }

    func aheadToggle(count: Int) -> some View {
        Button {
            showAhead.toggle()
            dismissRowState()
        } label: {
            HStack {
                Text(showAhead ? "\(count) ahead of you — Hide" : "\(count) ahead of you — Show")
                    .font(.system(size: 13, weight: .medium))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: showAhead ? "eye.slash" : "eye")
            }
            .foregroundStyle(Color(theme.inkColor))
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 10)
                .fill(Color.primary.opacity(theme.isDark ? 0.10 : 0.06)))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 18)
        .padding(.bottom, 8)
        .accessibilityLabel(showAhead
            ? "Hide \(count) annotations ahead of you"
            : "\(count) annotations ahead of you, hidden to avoid spoilers")
        .accessibilityHint(showAhead ? "" : "Shows them")
        .accessibilityIdentifier("annotationsAheadToggle")
    }

    /// An ahead row, once shown: an "Ahead" tag above it (read first by VoiceOver)
    /// and dimmed, so the line stays clear.
    @ViewBuilder
    func aheadTagged<Row: View>(_ ahead: Bool, @ViewBuilder row: () -> Row) -> some View {
        if ahead {
            VStack(alignment: .leading, spacing: 4) {
                Text("AHEAD")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Color(theme.accentColor))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color(theme.accentColor).opacity(0.14)))
                    .accessibilityLabel("Ahead of you")
                row().opacity(0.62)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("annotationsAheadRow")
        } else {
            row()
        }
    }
}
