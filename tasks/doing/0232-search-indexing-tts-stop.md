---
id: 0232
title: Search waits for indexing; read-aloud stops cleanly on close
owner: claude-sonnet (coordinator t1b)
depends-on: []
branch: task/0232-search-indexing-tts-stop
---

# 0232 Search waits for indexing; read-aloud stops cleanly on close

## Why (Eli, 2026-12-18: "do a long pass over the shpindle ios app codebase. there are some bugs hiding, find and fix them")
Coordinator audit 2026-12-18 (logs/audit-1218), findings E1-E6.

## 1. First search shows "No results" while the book is still indexing (high)
ReaderSearchCoordinator.swift ~160-173 (setup → enqueueBookIndexing, then
retriggerIfNeeded); BackgroundIndexingCoordinator.swift ~79-112 (enqueueIndexing
schedules a detached drain and returns); indexing starts only when the search
sheet first opens (ReaderContainerView.swift ~530). The debounced search and
the retrigger both run before rows land, and nothing re-runs the query, so a
never-searched book shows "No results" for words that are in it. (The DEBUG
bridge polls `service.isIndexed` as a workaround:
ReaderContainerView+DebugBridgeSearch.swift ~99-118.)
Fix: show an "Indexing book…" state (with progress if cheap) instead of
"No results" while the book isn't indexed, and re-run the current query when
indexing finishes. Also SearchViewModel.swift ~192-227: a stale search's early
return leaves `results=[]` with `hasSearched=true`, which can flash
"No results" while typing — keep the previous state instead.

## 2. Closing the book while reading aloud never stops TTS (med)
ReaderContainerView.swift ~565-571 onDisappear only calls
`ttsService.attachRemote(nil)`; `stop()` (TTSService.swift ~620-640) is the only
place that deactivates the `.playback` session with notify-others. Call
`ttsService.stop()` before detaching. Also remove `rateObserver`
(TTSService.swift ~198) on stop/deinit.

## 3. Manual resume after an interruption (low)
TTSService.swift ~612-625: manual/lock-screen `resume()` doesn't call
`configurePlaybackSession()`, while the auto-resume path (~62-67) does. After a
Siri/alarm interruption ending without `.shouldResume`, resume may play
nothing. Reactivate the session on resume.

## 4. Read-aloud bar hit targets (ui)
TTSControlBar.swift ~25-59: bare icons ~24-28 pt, spacing 16, Stop right next
to Pause (Stop resets the read-aloud place). Give each button a 44x44 hit area
(`.frame(minWidth:44,minHeight:44).contentShape(Rectangle())`) and put more
space between Stop and the play/skip group. Keep a11y labels.

## Done when
- Tests for: indexing state shown then results appear without editing the
  query; stale search doesn't flip to empty; closing reader stops TTS and
  deactivates the session; resume after interruption reactivates the session.
- Fast plan green.
