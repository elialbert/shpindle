// Purpose: Fit a whole number of lines in the paginated Readium viewport.
// Measure the line pitch, then put the leftover space
// below the text so the first line stays close to the reader bar.
// Measurements are generation-tokened: a result is applied only if nothing
// changed (refit, applied inset, detach, navigator) since it started.
//
// @coordinates-with: ReadiumReaderCoordinator.swift, ReaderMarginInfo.swift

#if canImport(UIKit)
import UIKit
import ReadiumNavigator
import ReadiumShared
import WebKit

extension ReadiumReaderCoordinator {
    /// The host owns the regular margins (`ReaderMarginInfo`). Put both shares of the line-fit
    /// remainder at the bottom to keep the page's top edge fixed.
    private var lineFitInsets: UIEdgeInsets {
        UIEdgeInsets(top: 0, left: 0, bottom: bottomInset(for: lineFitExtra), right: 0)
    }

    func bottomInset(for extra: CGFloat) -> CGFloat {
        ReaderMarginInfo.pagedBottomInset(
            viewportHeight: boundNavigator?.view.bounds.height ?? 0, extra: extra
        )
    }

    func navigatorContentInset(_ navigator: VisualNavigator) -> UIEdgeInsets? {
        lineFitInsets
    }

    enum PulledLineFit: Equatable {
        case measured(CGFloat)
        case unusable
        case stale

        var replacementInset: CGFloat? {
            switch self {
            case let .measured(extra): extra
            case .unusable: 0
            case .stale: nil
            }
        }
    }

    private var expectedLineFitHref: String? {
        restoreTarget.map { InkAnchorBuilder.normalizeHref($0.href.string) } ?? lastRenderedHref
    }

    /// Paragraph, else body; line-height may be null ("normal") so font size
    /// is reported for the 1.2x fallback. Never throws.
    private static let lineFitScript = """
    (function(){try{var e=document.querySelector('p')||document.body;
    if(!e){return [null,null,window.innerHeight,location.pathname];}var cs=getComputedStyle(e);
    var lh=parseFloat(cs.lineHeight),fs=parseFloat(cs.fontSize);
    return [isFinite(lh)?lh:null,isFinite(fs)?fs:null,window.innerHeight,location.pathname];}catch(x){return null;}})()
    """

    /// Measure the visible spread and, if the leftover changed, re-inset.
    /// `delay` waits for repagination (rotation, font change) first.
    func refitLines(delay: UInt64 = 0, afterRotation: Bool = false, afterPreferences: Bool = false) {
        guard let navigator = boundNavigator else { return }
        // An immediate refit (locationDidChange) must not pre-empt a pending
        // delayed one (rotation/prefs): it would measure before repagination.
        // The gate holds it and runs it when the delayed one ends if the
        // chapter changed meanwhile (task 0149).
        // Another chapter ends the check, even when the gate then holds this refit.
        if expectedLineFitHref != lineFitLateWatchHref { cancelLateTypographyWatch() }
        guard let run = lineFitGate.admit(delayed: delay > 0) else { return }
        lineFitTask?.cancel()
        // A refit in the watched chapter that is not itself a settings change
        // or a rotation (an immediate one, or a generic delayed one) can only
        // read the bridge's latest sample, which may still be the old
        // typography: the watch stays until the new CSS shows or its window
        // ends. A new settings change measures afresh. A rotation measures
        // afresh too, then re-arms the check with its own fit as baseline for
        // what is left of the window. Until one does, the check (chapter and
        // deadline) stays, so a second width change inherits it as well.
        var inheritedWatch: (href: String?, deadline: ContinuousClock.Instant)?
        if afterRotation, !afterPreferences, let href = lineFitLateWatchHref,
           let deadline = lineFitLateWatchDeadline, deadline > .now {
            inheritedWatch = (href, deadline)
            lineFitLateWatch?.cancel()
            lineFitLateWatch = nil
        } else if afterPreferences || afterRotation {
            cancelLateTypographyWatch()
        }
        lineFitGeneration += 1
        let generation = lineFitGeneration
        let expectedHref = expectedLineFitHref
        let before = delay > 0 ? visibleLineFitMessage(in: navigator) : nil
        let beforePreferences = afterPreferences ? before : nil
        let outgoingInstance = afterRotation ? before?.instance : nil
        let bridgeGeneration = delay > 0 ? bumpBridgeGeneration() : nil
        lineFitTask = Task { @MainActor [weak self, weak navigator] in
            var measuredFit = false
            // The chapter the fit describes: the pull reads the one shown when it starts.
            var measuredHref = expectedHref
            // Every way out ends the run, so a held refit is never lost.
            defer { self?.endLineFitRun(run, measuredHref: measuredHref, measured: measuredFit) }
            guard let self, let navigator, !Task.isCancelled, self.lineFitGeneration == generation else { return }
            let trace = delay > 0 ? self.layoutPerformance : nil
            var fit: PulledLineFit = .stale
            var usedBridge = false
            var waits: [Duration] = []
            // A settings change pulled before the bridge saw it apply.
            var pulledEarly = false
            // A settings change without a baseline uses the delayed pull.
            if self.bridgeAvailable(in: navigator), !afterPreferences || beforePreferences != nil {
                trace?.mark("lineFitStart")
                let matches: @MainActor (ReaderBridgeRuntime.Sample) -> Bool = { sample in
                    sample.message.instance != outgoingInstance
                        && (!afterPreferences || sample.message.hasLayoutChange(since: beforePreferences))
                        && (sample.message.kind != .scrollEnd || !afterRotation)
                        && ReaderMarginInfo.resolvedPitch(
                            lineHeight: sample.message.lineHeight, fontSize: sample.message.fontSize) != nil
                }
                let bridgeGeneration = bridgeGeneration ?? self.readerBridge.generation
                let first = LineFitBridgeWait.first(
                    delayed: delay > 0, afterRotation: afterRotation,
                    hasOutgoingInstance: outgoingInstance != nil, afterPreferences: afterPreferences)
                waits.append(first)
                var sample = await self.nextBridgeSample(
                    in: navigator, href: expectedHref, generation: bridgeGeneration,
                    timeout: first, matching: matches)
                // Rotation: a reused spread still on screen gets the bounded
                // pull, a loading replacement a longer deadline. Settings: no
                // layout change seen yet means pull now (see LineFitBridgeWait).
                if sample == nil, !Task.isCancelled, let rest = LineFitBridgeWait.second(
                    afterRotation: afterRotation, outgoingInstance: outgoingInstance,
                    afterPreferences: afterPreferences,
                    visible: self.visibleLineFitMessage(in: navigator).map {
                        LineFitBridgeWait.Visible(
                            instance: $0.instance, changedSinceBaseline: $0.hasLayoutChange(since: beforePreferences))
                    }) {
                    waits.append(rest)
                    sample = await self.nextBridgeSample(
                        in: navigator, href: expectedHref, generation: bridgeGeneration,
                        timeout: rest, matching: matches)
                } else if sample == nil, afterPreferences {
                    pulledEarly = true
                }
                if let sample, let extra = self.lineFit(of: sample, in: navigator) {
                    fit = .measured(extra)
                    usedBridge = true
                }
            } else if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            #if DEBUG
            await self.lineFitHoldForTests?()
            #endif
            guard !Task.isCancelled, self.lineFitGeneration == generation,
                  self.boundNavigator === navigator else { return }
            if !usedBridge {
                trace?.mark("lineFitStart")
                // `measureLineFit` reads the same href before it suspends.
                measuredHref = self.expectedLineFitHref
                fit = await self.measureLineFit(of: navigator)
            }
            guard !Task.isCancelled, self.lineFitGeneration == generation,
                  self.boundNavigator === navigator else { return }
            let isMeasured: Bool
            if case .measured = fit { isMeasured = true } else { isMeasured = false }
            measuredFit = isMeasured
            #if DEBUG
            self.lineFitRunsForTests.append(LineFitRunRecord(
                afterPreferences: afterPreferences, waits: waits, usedBridge: usedBridge, measured: isMeasured))
            #endif
            // A pull can run before Readium has applied the new CSS. The bridge
            // reports it when it lands; refit then (see `watchLateTypography`).
            if pulledEarly, case let .measured(extra) = fit {
                self.watchLateTypography(after: extra, href: measuredHref, in: navigator)
            }
            if let inheritedWatch, case let .measured(extra) = fit, measuredHref == inheritedWatch.href {
                self.watchLateTypography(
                    after: extra, href: measuredHref, until: inheritedWatch.deadline, in: navigator)
            }
            if isMeasured { trace?.mark("lineFitValid") }
            if usedBridge { trace?.mark("lineFitPush") }
            trace?.mark("lineFitMeasured")
            defer {
                if isMeasured { trace?.mark("lineFitApplied") }
                if let trace, !self.isPageCovered, self.layoutPerformance === trace {
                    self.layoutPerformance = nil
                    self.probeWebFrame(in: navigator, trace: trace)
                }
            }
            guard let extra = fit.replacementInset else { return }
            if !isMeasured {
                self.applyLineFit(extra, to: navigator)
                return
            }
            self.rememberLineFit(extra)
            guard self.needsLineFitUpdate(extra, in: navigator) else { return }
            self.applyLineFit(extra, to: navigator)
            self.measureRenderedPagination(delay: 150_000_000)
            self.refreshLinkRects(after: .milliseconds(150))
        }
    }

    /// Task 0149: a settings fit pulled at 0.6 s, with no layout change seen,
    /// may have read the old typography if Readium applies the CSS later. For
    /// the rest of the 2 s settings wait, a bridge sample in the same chapter
    /// whose fit differs from the pulled one starts a refit. Runs apart from
    /// `lineFitTask`, so a restore does not wait for it.
    private func watchLateTypography(
        after extra: CGFloat, href: String?, until deadline: ContinuousClock.Instant? = nil,
        in navigator: EPUBNavigatorViewController
    ) {
        lineFitLateWatch?.cancel()
        lineFitLateWatchHref = href
        var window = LineFitBridgeWait.preferencesRest
        #if DEBUG
        if let override = lateWatchWindowForTests { window = override }
        #endif
        let end = deadline ?? ContinuousClock.now + window
        lineFitLateWatchDeadline = end
        let remaining = ContinuousClock.now.duration(to: end)
        guard remaining > .zero else { lineFitLateWatchHref = nil; lineFitLateWatchDeadline = nil; return }
        lineFitLateWatch = Task { @MainActor [weak self, weak navigator] in
            guard let self, let navigator else { return }
            let sample = await self.nextBridgeSample(
                in: navigator, href: href, generation: self.readerBridge.generation,
                timeout: remaining
            ) { [weak self, weak navigator] sample in
                guard let self, let navigator, let fit = self.lineFit(of: sample, in: navigator) else { return false }
                return abs(fit - extra) > 0.001
            }
            guard sample != nil, !Task.isCancelled, self.boundNavigator === navigator else { return }
            #if DEBUG
            self.lateTypographyRefitsForTests += 1
            #endif
            // A generic delayed refit may be running: an immediate one would be
            // held and, in the same chapter, dropped. Let it finish first.
            if self.lineFitGate.delayedPending { await self.lineFitTask?.value }
            guard !Task.isCancelled, self.boundNavigator === navigator,
                  self.expectedLineFitHref == href else { return }
            self.lineFitLateWatch = nil
            self.lineFitLateWatchHref = nil
            self.lineFitLateWatchDeadline = nil
            self.refitLines()
        }
    }

    private func cancelLateTypographyWatch() {
        lineFitLateWatch?.cancel()
        lineFitLateWatch = nil
        lineFitLateWatchHref = nil
        lineFitLateWatchDeadline = nil
    }

    /// Task 0149: a delayed run measured the chapter shown when it started.
    /// A refit held back meanwhile runs now if the reader moved on.
    private func endLineFitRun(_ run: Int, measuredHref: String?, measured: Bool) {
        let followUp = lineFitGate.finish(
            run: run, measuredHref: measuredHref, currentHref: expectedLineFitHref, measured: measured)
        guard followUp, boundNavigator != nil, openProbeTask == nil else { return }
        #if DEBUG
        lineFitFollowUpsForTests += 1
        #endif
        refitLines()
    }

    private func visibleLineFitMessage(in navigator: EPUBNavigatorViewController) -> ReaderBridgeMessage? {
        navigator.viewIfLoaded.flatMap(Self.pageWebView(in:)).flatMap { readerBridge.sample(in: $0)?.message }
    }

    /// A pull only describes the spread and resource it was sent to.
    func measureLineFit(
        of navigator: EPUBNavigatorViewController, expectedHeight: CGFloat? = nil
    ) async -> PulledLineFit {
        guard let webView = Self.pageWebView(in: navigator.view), let url = webView.url else { return .stale }
        let expectedHref = expectedLineFitHref
        let result = await evaluate(Self.lineFitScript, in: navigator)
        guard boundNavigator === navigator, Self.pageWebView(in: navigator.view) === webView,
              webView.url == url, expectedLineFitHref == expectedHref,
              case let .success(value) = result else { return .stale }
        return Self.decodePulledLineFit(
            value, urlPath: url.path, expectedHref: expectedHref,
            readingOrder: navigator.publication.readingOrder.map(\.href), expectedHeight: expectedHeight
        ) { pitch in
            lineFit(pitch: pitch, in: navigator)
        }
    }

    static func decodePulledLineFit(
        _ value: Any?, urlPath: String, expectedHref: String?, readingOrder: [String],
        expectedHeight: CGFloat? = nil, fitForPitch: (CGFloat) -> CGFloat
    ) -> PulledLineFit {
        guard let fields = value as? [Any], fields.count == 4,
              let path = fields[3] as? String,
              let href = InkDisplayedPage.matchHref(path: path, readingOrderHrefs: readingOrder),
              expectedHref == nil || href == expectedHref,
              InkDisplayedPage.matchHref(path: urlPath, readingOrderHrefs: readingOrder) == href else {
            return .stale
        }
        guard let metrics = ReaderMarginInfo.decodeLineFitMeasurement(Array(fields.prefix(3))) else {
            return .unusable
        }
        if let expectedHeight, abs(metrics.height - expectedHeight) > 0.5 { return .stale }
        return .measured(fitForPitch(metrics.pitch))
    }

    func lineFit(of sample: ReaderBridgeRuntime.Sample, in navigator: EPUBNavigatorViewController) -> CGFloat? {
        guard let pitch = ReaderMarginInfo.resolvedPitch(
            lineHeight: sample.message.lineHeight, fontSize: sample.message.fontSize) else { return nil }
        return lineFit(pitch: pitch, in: navigator)
    }

    private func lineFit(pitch: CGFloat, in navigator: EPUBNavigatorViewController) -> CGFloat {
        // The unfitted page height. Not rebuilt from `innerHeight`: that is a
        // whole number, so adding the fractional inset back drifted and the
        // fit alternated on every turn, redrawing highlights (task 0053).
        return ReaderMarginInfo.lineFitExtra(
            viewportHeight: navigator.view.bounds.height, pitch: pitch,
            scale: navigator.view.window?.screen.scale ?? UIScreen.main.scale)
    }

    /// Task 0023: measures actual rendered screen pages (`[pageCount, scrollX, vw, sw, path]`)
    /// from the active spine WebView so ink resolution tracks viewport pagination
    /// across page turns, rotations, and font changes (never raw publication positions).
    /// Task 0050: not while a restore is pending; that layout is about to change,
    /// and ink resolved against it belongs to another page.
    func measureRenderedPagination(forHref explicitHref: String? = nil, delay: UInt64 = 0) {
        guard restoreTarget == nil, let navigator = boundNavigator else { return }
        inkPaginationTask?.cancel()
        inkPaginationGeneration += 1
        let generation = inkPaginationGeneration
        let targetHref = explicitHref ?? lastRenderedHref
        inkPaginationTask = Task { @MainActor [weak self, weak navigator] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            guard let navigator, !Task.isCancelled, self?.inkPaginationGeneration == generation else { return }
            // Task 0026: the probe returns the measurement plus the resource path.
            // Longer than a restore's: a dropped measurement loses the ink.
            let result = await self?.evaluate(
                InkDisplayedPage.probeScript, in: navigator, limit: 10_000_000_000)
            guard let self, !Task.isCancelled, self.inkPaginationGeneration == generation,
                  self.boundNavigator === navigator else { return }
            var probed: Any?
            if case let .success(value)? = result { probed = value }
            if self.showMeasuredDisplayedPage(fromProbeResult: probed) { return }
            guard let page = InkDisplayedPage.decode(
                from: probed, readingOrderHrefs: navigator.publication.readingOrder.map(\.href)),
                  page.href == (targetHref ?? self.lastRenderedHref) else { return }
            self.onRenderedPaginationChange?(page.href, page.metrics)
        }
    }

    /// Task 0058: the fit last used for this book, else for any book. A guess
    /// that the open restore checks against a fresh measurement.
    func seedLineFit(on navigator: EPUBNavigatorViewController) -> Bool {
        guard navigator.publication.metadata.layout != .fixed else { return false }
        // Task 0081: this typography's fit. The unkeyed one (older builds, or a
        // typography not seen yet) is only a guess the open then corrects.
        let stored = ReaderLineFitMemory.recall(
            book: fingerprintKey, signature: typographySignature, in: lineFitDefaults)
            ?? ReaderLineFitMemory.recall(book: fingerprintKey, signature: nil, in: lineFitDefaults)
        guard let stored else { return false }
        lineFitExtra = CGFloat(stored)
        navigator.additionalSafeAreaInsets = lineFitInsets
        return true
    }

    nonisolated static func lineFitKey(_ fingerprintKey: String?) -> String {
        fingerprintKey.map { "readerLineFit.\($0)" } ?? "readerLineFit"
    }

    private func rememberLineFit(_ extra: CGFloat) {
        ReaderLineFitMemory.remember(
            Double(extra), book: fingerprintKey, signature: typographySignature, in: lineFitDefaults)
        // Older builds and unseen typography read the unkeyed entry.
        lineFitDefaults.set(Double(extra), forKey: Self.lineFitKey(fingerprintKey))
        lineFitDefaults.set(Double(extra), forKey: Self.lineFitKey(nil))
    }

    func rememberOpenLineFit(_ extra: CGFloat) {
        let key = ReaderLineFitMemory.key(book: fingerprintKey, signature: typographySignature)
        guard lineFitDefaults.object(forKey: key) as? Double != Double(extra) else { return }
        rememberLineFit(extra)
    }

    /// Refit even when only the inset rounding changes with the viewport.
    func needsLineFitUpdate(_ extra: CGFloat, in navigator: EPUBNavigatorViewController) -> Bool {
        Self.needsLineFitUpdate(
            measured: extra, applied: lineFitExtra, expectedInset: bottomInset(for: extra),
            appliedInset: navigator.additionalSafeAreaInsets.bottom
        )
    }

    nonisolated static func needsLineFitUpdate(
        measured: CGFloat, applied: CGFloat, expectedInset: CGFloat, appliedInset: CGFloat
    ) -> Bool {
        abs(measured - applied) > 0.001 || abs(expectedInset - appliedInset) > 0.001
    }

    func applyLineFit(_ extra: CGFloat, to navigator: EPUBNavigatorViewController) {
        guard extra != lineFitExtra
                || bottomInset(for: extra) != navigator.additionalSafeAreaInsets.bottom else { return }
        lineFitGeneration += 1  // drop any measurement taken under the old inset
        lineFitExtra = extra
        // Spread views re-read the delegate inset when their safe area changes.
        navigator.additionalSafeAreaInsets = lineFitInsets
        bumpBridgeGeneration()
    }

    /// Teardown: cancel pending work and give the insets back.
    func resetLineFit() {
        lineFitTask?.cancel()
        lineFitTask = nil
        cancelLateTypographyWatch()
        lineFitGate.reset()
        lineFitGeneration += 1
        lineFitExtra = 0
        lastFitPreferences = nil
        boundNavigator?.additionalSafeAreaInsets = .zero
    }

    nonisolated static func requiresLayoutRefit(
        from previous: EPUBPreferences, to current: EPUBPreferences
    ) -> Bool {
        var layout = previous
        // Color and appearance preferences affect paint only.
        layout.textColor = current.textColor
        layout.backgroundColor = current.backgroundColor
        layout.theme = current.theme
        return layout != current
    }

    /// Only reflowable text repaginates under a preference change, so only it
    /// needs the place restored. Fixed layout keeps its pages.
    nonisolated static func restoresPlaceAfterPreferenceChange(layout: ReadiumShared.Layout?) -> Bool {
        layout != .fixed
    }

    /// Refits when a submitted preference changes layout.
    func preferencesChanged(_ preferences: EPUBPreferences) {
        defer { lastFitPreferences = preferences }
        // Fits measured from here on belong to the new typography.
        typographySignature = ReaderLineFitMemory.signature(of: preferences)
        guard let last = lastFitPreferences,
              Self.requiresLayoutRefit(from: last, to: preferences) else { return }
        if let navigator = boundNavigator,
           Self.restoresPlaceAfterPreferenceChange(layout: navigator.publication.metadata.layout),
           restoreTarget ?? lastDeliveredLocation != nil {
            // The restore's reveal measures the pagination again.
            restoreAfterReflow(afterRotation: false)
        } else {
            refitLines(delay: 600_000_000, afterPreferences: true)
            measureRenderedPagination(delay: 350_000_000)
        }
        remeasureLinkRects()
    }

    func observeRotationForLineFit() {
        guard rotationObserver == nil else { return }
        rotationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                if self?.layoutPerformance?.operation != .rotation {
                    self?.refitLines(delay: 600_000_000)
                }
                self?.measureRenderedPagination(delay: 350_000_000)
                self?.remeasureLinkRects()
            }
        }
    }
}
#endif
