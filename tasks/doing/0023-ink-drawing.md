---
id: 0023
title: Finger-drawn translucent highlighter ink on pages, synced with shpindex
owner: agy
depends-on: shpindex/0020
spec: shpindex docs/specs/sync-protocol.md §5 (annotations, ink payload), §6 (ink anchor locators), §7.2–§7.4, §8, §9, §18 (Q22–Q26)
branch: task/0023-ink-drawing
---

# 0023 — Translucent highlighter ink annotations

Owner feature request (Eli, 2026-12-06): finger drawing on a book page that
syncs across devices, rendered as a see-through highlighter (translucent ink).

## Wanted

1. **Draw mode toggle in the reader chrome.**
   - Add a **Draw / Highlighter** toggle control in the reader chrome toolbar.
   - Entering draw mode dismisses the main settings overlay and shows a compact
     floating draw toolbar (color swatches, undo, eraser toggle, Done) so the
     page stays unobstructed while drawing.
   - **While in draw mode, page-turn taps, page-turn swipes, text selection, and
     link taps are disabled.** Every single-finger drag on the page draws (or
     erases when the eraser is active). Tapping Done exits draw mode and
     restores normal reader gestures and overlay-dismiss behaviour (0022).

2. **Translucent highlighter ink overlay (custom `Canvas` / `CAShapeLayer` recommended).**
   - **Recommended approach: lightweight custom overlay (`CAShapeLayer` /
     CoreGraphics / SwiftUI `Canvas`) rather than `PKCanvasView` (PencilKit).**
     Reason: the sync wire format uses normalized `0..10000` integer coordinates
     and uniform flat-alpha highlighter strokes (`opacity ≈ 0.35`), which is
     simpler, deterministic across devices, and avoids wrapping/converting
     PencilKit's opaque binary `PKDrawing` format.
   - Render each stroke with rounded line caps/joins and uniform translucent
     highlighter alpha (default `opacity = 0.35`) over the page text without
     opaque darkening where a single stroke crosses itself (composite each ink
     layer/stroke group at `opacity` with `.multiply` or standard alpha over the
     page content box).
   - Capture finger drags in the **page content box** coordinate space (the
     reader's page content area excluding page margins), normalize points to
     integers `0..10000` (`0` = top/left, `10000` = bottom/right), and apply
     lightweight point decimation/simplification (minimum distance or
     Ramer–Douglas–Peucker) so smooth strokes stay compact and well inside the
     server's 4000-point and 64 KiB compact-JSON budget per record.
   - Record `width` in normalized units relative to authored page content box
     width (default `~0.03`), `opacity` (`0.35`), and `layout` fingerprint
     (`aspect_ratio` = authored content box `width / height` excluding margins,
     `font_size`, and `layout_id` such as `"readium-epub-paginated-v1"`).
   - **One `ink` record per drawing session on a page** (a set of strokes), not
     one record per stroke. If a session reaches the 4000-point budget (or the
     user switches color), flush the current record and transparently start a
     new `ink` record on the same page.

3. **Color picker, undo, and eraser.**
   - **Color picker:** reuse the existing highlight palette names (`yellow`,
     `green`, `blue`, `pink`, `purple`, `orange`, matching `highlight` colors).
   - **Undo:** removes the last drawn stroke in the current draw session,
     rewriting the `ink` record (or deleting/tombstoning it if it was the only
     remaining stroke).
   - **Eraser:** tapping or dragging across a stroke removes the hit stroke(s)
     from the caller's `ink` record(s) on the current page. Evaluate eraser
     hit-testing in the **rendered** content-box coordinate space under the §6
     reflow transform (using the rendered stroke width `stroke_px`, or via the
     inverse transform) so erasing stays accurate after rotation or reflow. If
     strokes remain, rewrite the whole `ink` record (`annotation/upsert`); if
     the last stroke is removed, delete the record (`annotation/delete`,
     producing a tombstone). Teammate read-only ink is never erased.

4. **Local persistence (SwiftData) and shpindex sync.**
   - Persist `ink` annotations locally in SwiftData alongside highlights, notes,
     and bookmarks (storing `id`, `bookId`, anchor `locator`, `color`, `opacity`,
     `width`, `strokes`, `layout`, `rev`, `deleted` tombstone state, and outbox
     entries; plus read-only teammate `ink` rows keyed by `(userId, id)`).
   - Integrate `kind: "ink"` into the existing shpindex sync client:
     - Push `annotation/upsert` and `annotation/delete` ops with the §5/§7.3
       fields (`locator`, `color`, `strokes`, `opacity`, `width`, `layout`,
       `file_sha256`, `client_created_at`).
     - Pull `kind: "ink"` from `GET /v1/sync/changes` and `GET /v1/team/changes`,
       applying creates, whole-record updates, and tombstones.
     - Handle whole-record `conflict` responses by adopting the server `entity`,
       and `gone` responses by deleting locally (§7.3, §8).
     - **Privacy eviction and tenant reconciliation (§7.2, §7.4, §9):**
       - On `team_member` (`deleted: true`, emitted when a teammate disables
         `share_with_team`, is disabled, or leaves the team — no individual
         `team_annotation` tombstones are sent), evict all locally cached
         teammate `ink` rows authored by that `userId`.
       - On `410 cursor_expired` from `/v1/team/changes`, stage full snapshot
         pages (`ts:` through `has_more: false`) and atomically replace the
         local teammate `ink` store so stale teammate ink disappears.
       - On `410 cursor_expired` with `reason: "tenant_changed"` or
         `"tenant_and_epoch_changed"` (including push-triggered `epoch_changed`
         when the snapshot's `tenant_id` differs from the stored `tenant_id`),
         evict old-tenant synced `ink` rows, remove pending `ink` outbox ops
         targeting evicted old-tenant books, retain never-synced local-only ink
         (rebuilding outbox with fresh `op_id`s and `base_rev = 0` on combined
         recovery), and resync/replace the teammate `ink` cache.

5. **Page anchoring and layout reflow (EPUB Readium first; TXT/MD optional).**
   - Anchor each `ink` record to the Readium `Locator` of the **start of the
     current page**, **requiring** `href` and `locations.progression` (in
     `[0, 1]`), and populating `locations.position` (when known) and
     `locations.totalProgression` (`text.after` optional).
   - Render caller (and visible teammate) `ink` annotations on the resolved
     anchor page in the **EPUB (Readium) reader first**:
     - **Page resolution & fallback (§6):** resolve the page in `href` whose
       progression range contains `locations.progression` (using
       `locations.position` to disambiguate when known). If `locations.progression`
       cannot be resolved to an exact page, fall back to `locations.position`
       within `href` when present and resolvable, otherwise clamp/snap to the
       nearest valid page in `href` (page 0 if out of range). If `href` is absent
       from the current rendition, never discard the annotation — keep it stored
       and accessible outside the page overlay.
     - **Exact reflow rendering transform (§6):** define the **content box** as
       the reader's page content area excluding page margins, with origin `(0, 0)`
       top-left and dimensions `(W_c, H_c)`. Render with an **aspect-preserving
       uniform scale centered in the current content box**:
       - `A_s = layout.aspect_ratio`, `W_r = min(W_c, H_c * A_s)`,
         `H_r = W_r / A_s`, `dx = (W_c - W_r) / 2`, `dy = (H_c - H_r) / 2`.
       - Map each integer `(x, y)` in `[0, 10000]` to
         `px = dx + (x / 10000) * W_r`, `py = dy + (y / 10000) * H_r`, and
         scale stroke width by the same uniform factor: `stroke_px = width * W_r`.
       - When `W_c / H_c == A_s`, this reduces to direct `(W_c, H_c)` mapping
         (`dx = dy = 0`, `stroke_px = width * W_c`). Note that matching
         `aspect_ratio` + `font_size` on different absolute viewport sizes can
         still repaginate, so `layout` is a reflow indicator while anchoring uses
         `locator` and rendering always applies the transform above.
       - **Concrete rotation/reflow fixture:** authored `A_s = 0.6`,
         `width = 0.03`, rendered into landscape content box `W_c = 600`,
         `H_c = 300` → `W_r = 180`, `H_r = 300`, `dx = 210`, `dy = 0`,
         `stroke_px = 5.4`; `(0, 0)` → `(210, 0)`, `(5000, 5000)` → `(300, 150)`,
         `(10000, 10000)` → `(390, 300)`.
   - Keep the ink overlay view and model format-agnostic; TXT/MD reader support
     is optional in this task.

## Out of scope

- Web UI rendering of ink.
- Stroke-level CRDT merging across concurrent devices.
- Apple Pencil pressure/tilt/shading fidelity or PencilKit-only tool palettes.
- TXT/MD reader ink rendering (optional stretch only; EPUB Readium is required).

## Done when

- Unit tests cover:
  - Coordinate normalization/denormalization (`0..10000` round-trip and clamping),
    stroke simplification, 4000-point budget rollover, and compact JSON wire
    encoding/decoding matching `sync-protocol.md` §5.
  - Page anchor construction (`href` + `locations.progression` required,
    `position` when known) and page resolution fallback: exact `href` +
    `progression` match, fallback to `locations.position` / nearest valid page
    in `href` when progression cannot resolve, and non-destructive retention
    when `href` is missing.
  - Exact aspect-preserving centered reflow transform using the concrete
    rotation/reflow fixture above (verifying `W_r`, `H_r`, `dx`, `dy`, mapped
    coordinates, `stroke_px`, and eraser hit-testing under the transform).
  - Draw mode gesture gating (draw mode active → edge taps/swipes do not turn
    the page; draw mode exited → page turns work as before).
  - Undo last stroke and eraser hit-testing on matching and rotated/reflowed
    viewports (rewrites record when strokes remain; tombstones/deletes record
    when the last stroke is removed; never erases teammate ink).
  - SwiftData persistence and sync client push/pull/conflict/tombstone round-trip
    for `kind: "ink"` and teammate `team_annotation` ink.
  - Privacy eviction and tenant reconciliation for the ink store and outbox:
    - `team_member` (`deleted: true`) evicts cached teammate `ink` rows when a
      teammate disables sharing or is removed (without individual annotation
      tombstones).
    - Teammate snapshot replacement (`410` on `/v1/team/changes`) atomically
      replaces the teammate `ink` cache and drops unseen rows.
    - Tenant-change (`tenant_changed`) and combined tenant/epoch
      (`tenant_and_epoch_changed`, including push-triggered `epoch_changed` with
      a changed `tenant_id`) reconciliation removes old-tenant synced `ink` rows
      and pending `ink` outbox ops on evicted books while preserving
      never-synced local ink.
- Full default test plan green.
