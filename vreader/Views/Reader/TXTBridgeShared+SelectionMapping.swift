// Purpose: TXTBridgeShared's selection-notification routing — posts the
// selection notifications (popover/highlight/annotation/define) with the
// chunk-local → document-global offset conversion. Split from
// TXTBridgeShared.swift to keep both under the ~300-line guideline.
//
// Key decisions:
// - postSelectionNotification unifies single-TV and chunked versions via
//   optional chunkOffset.
//
// @coordinates-with TXTBridgeShared.swift, TXTTextViewBridge.swift,
//   TXTChunkedReaderBridge.swift, SelectionCardFallback.swift,
//   ReaderNotifications.swift

import UIKit

extension TXTBridgeShared {

    /// Posts a selection notification with text and UTF-16 range.
    /// For chunked readers, pass `chunkOffset` to convert chunk-local to document-global.
    ///
    /// WI-7c5a: for `.readerSelectionPopoverRequested`, the wire
    /// format is a typed `SelectionPopoverRequestPayload` — this
    /// helper delegates to `SelectionPopoverRequest.post(...)` so
    /// that enum stays the single owner of the popover wire format.
    /// `requestToken` defaults to `nil` (TXT / MD / chunked never
    /// supply one — only EPUB's WI-7c5b producer does, and it does
    /// not route through this helper). For every other notification
    /// name the object remains a bare `TextSelectionInfo`.
    @MainActor
    static func postSelectionNotification(
        _ name: Notification.Name,
        from textView: UITextView,
        range: NSRange,
        chunkOffset: Int = 0,
        requestToken: UUID? = nil
    ) {
        guard range.location != NSNotFound,
              range.location >= 0,
              range.length >= 0 else { return }
        let text = textView.text ?? ""
        let nsText = text as NSString
        guard range.location <= nsText.length,
              range.length <= nsText.length - range.location else { return }
        let info = TextSelectionInfo(
            selectedText: nsText.substring(with: range),
            startUTF16: chunkOffset + range.location,
            endUTF16: chunkOffset + range.location + range.length
        )
        if name == .readerSelectionPopoverRequested {
            SelectionPopoverRequest.post(selection: info, requestToken: requestToken)
        } else {
            NotificationCenter.default.post(name: name, object: info)
        }
    }
}
