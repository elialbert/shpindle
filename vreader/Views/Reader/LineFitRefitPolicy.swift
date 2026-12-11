// Purpose: Task 0149. When a line fit runs and how long it waits for the
// reader bridge. Pure, so the races around it can be unit tested.
//
// @coordinates-with: ReadiumReaderCoordinator+LineFit.swift

import Foundation

/// Admits line-fit runs. A delayed run (rotation, settings) waits for
/// repagination, and an immediate run (a location change) started meanwhile
/// would measure too early, so it is held back. It is not forgotten: the
/// delayed run measured the chapter shown when it started, so if the reader
/// has moved to another chapter since, a fit for that one runs at the end.
struct LineFitRefitGate: Equatable {
    private(set) var delayedPending = false
    private(set) var heldImmediate = false
    private var run = 0

    /// The run's token, or nil when an immediate run is held back.
    mutating func admit(delayed: Bool) -> Int? {
        if !delayed, delayedPending {
            heldImmediate = true
            return nil
        }
        // A new run measures the current chapter, which covers a held one.
        heldImmediate = false
        delayedPending = delayed
        run += 1
        return run
    }

    /// A run ended, measured or not. True when an immediate fit must run now.
    /// A run that a newer one or `reset()` replaced changes nothing.
    mutating func finish(run token: Int, measuredHref: String?, currentHref: String?, measured: Bool) -> Bool {
        guard token == run, delayedPending else { return false }
        delayedPending = false
        defer { heldImmediate = false }
        return heldImmediate && (!measured || measuredHref != currentHref)
    }

    mutating func reset() {
        delayedPending = false
        heldImmediate = false
        run += 1
    }
}

/// How long a line fit waits for a matching bridge sample.
enum LineFitBridgeWait {
    /// A settings change shows in the bridge within a few frames. Past this
    /// with no layout change seen, the fit pulls instead.
    static let preferencesFirst: Duration = .milliseconds(600)
    /// The rest of the settings wait, once a change is seen.
    static let preferencesRest: Duration = .milliseconds(1400)
    static let rotationReused: Duration = .milliseconds(1500)
    static let rotationReplacement: Duration = .milliseconds(4500)

    static func first(
        delayed: Bool, afterRotation: Bool, hasOutgoingInstance: Bool, afterPreferences: Bool
    ) -> Duration {
        if afterRotation { return hasOutgoingInstance ? rotationReused : .seconds(6) }
        if afterPreferences { return preferencesFirst }
        return delayed ? .seconds(2) : .milliseconds(250)
    }

    /// The spread shown when the first wait ran out.
    struct Visible: Equatable {
        let instance: String
        /// Its mutation counter moved past the settings baseline.
        let changedSinceBaseline: Bool
    }

    /// After a first wait with no sample: wait again, or nil to pull now.
    /// - Rotation: a width change can reuse the spread. Still on screen after
    ///   1.5 s, it gets the bounded pull; a replacement (loading, or another
    ///   instance) gets the longer deadline.
    /// - Settings: no change seen means none is coming soon; pull. A change
    ///   seen, or another spread, gets the rest of the 2 s.
    static func second(
        afterRotation: Bool, outgoingInstance: String?, afterPreferences: Bool, visible: Visible?
    ) -> Duration? {
        if afterRotation {
            guard let outgoingInstance, visible?.instance != outgoingInstance else { return nil }
            return rotationReplacement
        }
        if afterPreferences {
            guard let visible else { return preferencesRest }
            return visible.changedSinceBaseline ? preferencesRest : nil
        }
        return nil
    }
}

#if DEBUG
/// How a line-fit run measured, for tests.
struct LineFitRunRecord: Equatable {
    let afterPreferences: Bool
    /// The bridge waits it used, in order. Empty when it went straight to a pull.
    let waits: [Duration]
    let usedBridge: Bool
    let measured: Bool
}
#endif
