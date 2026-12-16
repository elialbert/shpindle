---
id: 0227
title: Reply to a teammate's highlight from the reader
owner: claude-opus (worker vreader-0227)
depends-on: booksync 0050 (reply_to field, deployed to prod)
branch: task/0227-reply-to-teammate-highlight
---

# 0227 Reply to a teammate's highlight

## Why (Eli, 2026-12-15)
Reading, he tapped Sara's highlight and got the "sara's highlight" sheet with her
note. "the interface should support adding my comment to the same highlight."
Eli's own request, so OK despite maintenance mode.

## Server contract (booksync 0050)
Annotations carry optional `reply_to: {user_id, annotation_id}` (highlight/note
kinds only, immutable after create, one level: always point at the root).
A reply is the user's **own** annotation: copy the parent's locator (incl.
`text`), color and `file_sha256`; reply text goes in `note`; kind `highlight`.
Never write to the teammate's row.

## Deliverables
1. **Model + sync**: `replyTo` (userId, annotationId) on the local annotation
   model, persisted (migration), pushed and pulled, also decoded from the
   teammate feed. Older rows = nil. Not editable after create.
2. **Sheet** (`Views/Reader/Team/TeammateAnnotationCard.swift` and the tap
   path in `TeammateAnnotationTap.swift`, plus whatever presents it in
   EPUB and PDF): the sheet for a highlight becomes a thread: the root
   (teammate's or mine), then replies (mine and other teammates' that point
   at that root) in created order, each with its avatar/name, then a "Reply"
   text field + send. Sending creates the reply annotation. My own replies
   can be edited/deleted from the thread like my other notes.
   Tapping a reply's highlight opens the root's thread.
3. **Rendering**: when a reply's root is visible, draw one highlight, not two
   overlapping ones, with stacked avatars/badges at the margin (the "s" badge
   becomes e.g. "s e"). If the root is missing (deleted, sharing off), the
   reply renders as my normal highlight with its note. EPUB and PDF both.
4. **Lists**: replies stay in my highlights list (show "↳ reply to Sara");
   the merged list groups a reply under its root when both are present.
5. **Tests**: model round-trip and sync encode/decode; thread assembly
   (root + replies ordering, missing root fallback, reply of a reply points
   at root); render de-dup. Self-review edge cases: relaunch, offline reply
   then sync, root deleted after reply, VoiceOver labels on thread and reply
   field, keyboard not covering the field.

## Done when
CI + deploy gate green, deployed to the phone; Eli checks replying to one of
Sara's notes.
