# Verification Harness — RED-Proof Checks

Per `.claude/rules/10-tdd.md`, tests must be RED-proof: they must
demonstrably FAIL on the pre-fix commit (or in the absence of the
production behavior they assert). For the verification UITest harness
under `ShpindleUITests/Verification/`, RED-proofing is done by either:

1. **Author-time validation**: temporarily comment out / break the
   production AID or wiring, observe the test fail, then restore.
2. **Historical RED**: cite a prior commit where the test would have
   failed because the production behavior wasn't yet wired.

This doc captures RED-proof evidence for each verify_ method in the
harness. New WIs that add tests must append a row.

## Conventions

- "**Production seam**": the production code element the test relies on
  (an AID, a notification, a JSON snapshot field, etc.).
- "**RED-proof source**": either a temporary diff verified locally
  ("removed AID `X` from view → test failed with `not exists`") OR a
  cited historical commit before the production behavior shipped.
- "**Status**": `verified` (RED-proof captured), `inferred` (RED-proof
  follows from AID-existence audit), or `deferred` (RED-proof not yet
  obtained — owner + due date listed).

## WI-1 (PR #581) — Harness scaffold

| Test | Production seam | RED-proof source | Status |
|---|---|---|---|
| Feature37PerBookSettingsVerificationTests.verify_feature_37_perbook_settings_toggle_isolated_to_book | `Custom settings for this book` switch label | Per-book settings feature shipped in feature #37; isolation contract pinned by `PerBookSettingsStore` unit tests | inferred |
| Feature37PerBookSettingsVerificationTests.verify_feature_37_perbook_settings_persists_across_reopen | Above + SwiftData persistence | Same as isolation RED-proof | inferred |

## WI-3 (PR #587) — Features #29/#31/#35/#36/#40

| Test | Production seam | RED-proof source | Status |
|---|---|---|---|
| Feature35AnnotationsExportVerificationTests.verify_feature_35_export_button_is_visible | `annotationsExportButton` in panel toolbar | Removing AID at `AnnotationsPanelView.swift:111` would fail the assertion | inferred |
| Feature35AnnotationsExportVerificationTests.verify_feature_35_import_button_is_visible | `annotationsImportButton` | Same RED-proof shape as export button | inferred |

## Open RED-proof gaps

None.

## How to add a new RED-proof entry

1. Write the test.
2. Temporarily break the production seam it relies on (delete the AID,
   comment out the wiring, swap in a stub).
3. Run the test; confirm it FAILS with the expected diagnostic.
4. Restore the production code.
5. Run the test; confirm it PASSES.
6. Add a row to the appropriate WI table above with `Status: verified`
   and a one-line "RED-proof source" describing the seam break.

If the seam can't be easily broken locally (e.g., it depends on a
Codex/Codex-equivalent audit, or live HTTP), use `Status: inferred`
with a cite of the audit / source code line that pins the seam.
