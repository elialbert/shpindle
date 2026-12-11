# 0127 proposal: keep the reading place by its text (not shipped)

Task 0127 could not reproduce "reopen lands one page off" in the simulator
(see the task branch's ReaderRenderReopenTests), so this fix was not merged.
It is kept here in case the phone's `reopen` trace shows that the saved
position was re-quantised by sync (suspect 5) or that the layout changed
between sessions (suspect 4).

What it does: saves the text at the top of the page (Locator `text`, so it
travels through storage and sync), and after the progression restore lands,
moves to the page holding that text if it differs, while the page is covered.

These files are outside the app's source folders on purpose: they are not
wired in and do not build as they are. To wire them in:

- Move `ReadiumTextAnchor.swift` and `ReadiumReaderCoordinator+TextAnchor.swift`
  to `vreader/Views/Reader/`, and `ReadiumTextAnchorTests.swift` to
  `vreaderTests/Views/Reader/`; run xcodegen.
- `ReadiumReaderCoordinator`: add `restoreAnchor: Locator.Text?`,
  `anchorCheckTask`, `anchorCaptureTask`, and an
  `onAnchoredLocation: ((Locator) -> Void)?` callback; cancel `anchorCheckTask`
  in `cancelOpenProbe()`, clear `restoreAnchor` in `detach()`; call
  `anchorDeliveredLocation(_:)` from `deliver(_:)`.
- `attach(navigator:restoring:)` / `ReadiumNavigatorRepresentable`: pass
  `ReadiumTextAnchor.splitForRestore(saved).target` as Readium's
  `initialLocation` and keep `.anchor` in `restoreAnchor`.
- `endRestore(reached:measuredPage:)`: return early when
  `checkTextAnchorBeforeEnding(reached:measuredPage:)` is true;
  `restoreAfterLineFit()`: do nothing while `anchorCheckTask != nil`;
  make `goForRestore` internal.
- Host: wire `onAnchoredLocation` to `viewModel?.save(readiumLocator:)` only.
- Prove it first: a render test that reopens on a layout where the saved
  progression and the saved text are on different pages.
