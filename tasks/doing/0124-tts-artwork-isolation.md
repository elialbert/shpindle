---
id: 0124
title: HOTFIX read-aloud crash — lock-screen artwork closure traps on MediaPlayer queue
owner: claude-sonnet (coordinator t1b)
depends-on:
branch: task/0124-tts-artwork-isolation
---

# 0124 — Read aloud crashes the app immediately (main-actor trap in now-playing artwork)

Priority: phone crash on main (85ede72d, PR #127). Eli taps Read aloud → app dies.

Crash log: factory `logs/crash/shpindle-2026-12-10-141717.ips`. EXC_BREAKPOINT (SIGTRAP) on MediaPlayer's `*/accessQueue`:
`_dispatch_assert_queue_fail` ← `swift_task_isCurrentExecutorWithFlagsImpl` ← closure #1 in `static TTSRemoteController.info(metadata:chapter:playing:cover:)` ← `-[MPMediaItemArtwork jpegDataWithSize:]` ← `MPNowPlayingInfoCenter _onQueue_pushNowPlayingInfoAndRetry`.

Cause: `vreader/Services/TTS/TTSRemoteController.swift` is `@MainActor`; the `MPMediaItemArtwork(boundsSize:) { _ in image }` closure (~line 203) inherits main-actor isolation, and Swift 6 asserts it at runtime when MediaPlayer calls it off the main thread. Only hits books with a cover.

## Do
1. Build the artwork closure in a nonisolated context with an `@Sendable` closure (e.g. `nonisolated static func artwork(for:)`), and make `info(...)` nonisolated if it touches no main-actor state.
2. Audit every other closure handed to MediaPlayer / AVFoundation in the TTS code (cover provider, MPRemoteCommandCenter handlers, AVAudioSession notification observers, AVSpeechSynthesizer delegate) for the same inherited-isolation trap. Fix any that can be called off-main.
3. Regression test: call the artwork's `image(at:)` from a background queue (e.g. `DispatchQueue.global().sync`) and assert no trap; same for any other fixed closure where practical.
4. Fast plan green; every xcodebuild via `guirun buildq`.

## Phone check (for Eli)
Open a book with a cover, tap Read aloud: it speaks, no crash. Lock the phone: keeps reading, lock screen shows cover + controls.
