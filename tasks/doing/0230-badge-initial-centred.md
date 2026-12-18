---
id: 0230
title: Centre the initial inside teammate badges
owner: claude-sonnet (coordinator t1b)
depends-on: []
branch: task/0230-badge-initial-centred
---

# 0230 Centre the initial inside teammate badges

## Why (Eli, 2026-12-17, after 0229 deployed)
"its looking great, placement wise. however, the initial in the circle rests
on the bottom of the circle. can you center it?" Eli's own request.

## Cause (EPUB, likely)
`ReadiumTeammateBadge.template` (ReadiumDecorationHighlightAdapter+Teammates.swift):
`height:14px; box-sizing:border-box; border:1px` leaves a 12px content box, but
`font: 600 9px/14px` sets a 14px line box, so the glyph sits low. Fix so the
letter is optically centred (e.g. flex centring + line-height matching the
inner box; `text-box: trim-both cap alphabetic` as a progressive enhancement
where supported, iOS deployment target is 17). Check one- and two-letter
initials and "+N"/reply badges if they share the class.

## PDF
`PDFTeammateAnnotationRenderer.makeBadge` uses a `.freeText` annotation, which
draws text from the top of the frame. Check how the letter sits there; if it
is off-centre, centre it (e.g. a custom PDFAnnotation subclass drawing the
circle and a centred string). Keep tap hit-testing unchanged.

## Done when
- Initial visually centred (vertically and horizontally) in EPUB and PDF
  badges, dark and light themes. Simulator crops at 4x+ zoom of an EPUB badge
  and a PDF badge, before and after, named in the report.
- Existing badge tests pass (0164/0227/0229 badge tests, adapter markup test).
