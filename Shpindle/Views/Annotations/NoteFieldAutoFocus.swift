// Purpose: Focus a note text field once its sheet/popover has finished presenting,
// so the keyboard comes up without a second tap (task 0176).
//
// Setting focus in `init`/immediately in `onAppear` races the presentation
// animation and the keyboard gets dropped, so focus is applied after a short
// settle delay. The `.task` is cancelled when the view goes away, so a sheet
// dismissed (or a highlight swapped) before the delay elapses never takes focus.

import SwiftUI

private struct NoteFieldAutoFocus: ViewModifier {
    var focus: FocusState<Bool>.Binding
    static let settleDelay: Duration = .milliseconds(350)

    func body(content: Content) -> some View {
        content
            .focused(focus)
            .task {
                try? await Task.sleep(for: Self.settleDelay)
                guard !Task.isCancelled else { return }
                focus.wrappedValue = true
            }
    }
}

extension View {
    /// Focuses this field (raising the keyboard) shortly after it appears.
    func autoFocusNoteField(_ focus: FocusState<Bool>.Binding) -> some View {
        modifier(NoteFieldAutoFocus(focus: focus))
    }
}
