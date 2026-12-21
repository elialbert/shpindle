#if canImport(UIKit)
import UIKit
import ImageIO
@_spi(ExperimentalTargetElement) import ReadiumNavigator
@preconcurrency import ReadiumShared
import WebKit

extension ReadiumReaderCoordinator {
    func observeReaderTaps(on navigator: EPUBNavigatorViewController) {
        // The legacy delegate tap receives only the point. Observe the same
        // activation with its content target so each tap takes a single route.
        readerTapObserver = navigator.addObserver(ReaderTapObserver { [weak self] event, begunAt in
            await self?.handleReaderTap(event, begunAt: begunAt) ?? false
        })
    }

    func cancelImageLoad() {
        imageLoadTask?.cancel()
        imageLoadTask = nil
    }

    func dismissChromeOnPageTap() -> Bool {
        ReaderTapZoneRouter.dismissVisibleChrome(
            isDrawModeActive: isDrawModeActive, isChromeVisible: isChromeVisible
        )
    }

    private func handleReaderTap(_ event: PointerEvent, begunAt: ContinuousClock.Instant) async -> Bool {
        // Suppression is checked on both sides of the wait: a grace window can
        // run out during it, and a popover can come up (task 0060).
        guard !ReaderTapZoneRouter.isSuppressed(),
              !(await linkClaimsTap(at: event.location, begunAt: begunAt)),
              InkDrawModeGestureGate.allowsPageTurnTap(isDrawModeActive: isDrawModeActive),
              let navigator = boundNavigator,
              !ReaderTapZoneRouter.isSuppressed(),
              // Task 0228: not while a sheet is over the page or sliding away.
              ReaderPresentationGate.coveringController(of: navigator.view) == nil else { return false }

        let bounds = navigator.view.bounds
        // Task 0244: a tap in the edge strip is a grip, not a turn or a chrome toggle.
        if ReaderTapZoneRouter.swallowsEdgeTap(
            x: event.location.x - bounds.minX, y: event.location.y - bounds.minY,
            totalWidth: bounds.width, totalHeight: bounds.height) { return false }
        if bounds.width > 0, bounds.height > 0 {
            PositionTrace.noteTouch(x: event.location.x / bounds.width, y: event.location.y / bounds.height)
        }
        let imageTarget = event.targetElement.flatMap {
            $0.content is ImageContentElement || $0.content is SVGContentElement ? $0 : nil
        }
        switch EPUBReaderTapAction.resolve(
            at: event.location, viewport: navigator.view.bounds, imageFrame: imageTarget?.frame,
            isChromeVisible: isChromeVisible
        ) {
        case .openImage:
            guard navigator.currentSelection == nil else { return false }
            if let imageTarget, let source = EPUBViewerImage.Source(imageTarget.content) {
                openImage(source, size: imageTarget.frame.size, in: navigator)
            } else {
                cancelImageLoad()
                ReaderTapZoneRouter.dispatch(.toggleChrome, readerToken: readerToken)
            }
            return true
        case let .reader(action):
            cancelImageLoad()
            ReaderTapZoneRouter.dispatch(action, readerToken: readerToken)
            return isChromeVisible && action == .toggleChrome
        }
    }

    /// Task 0060. WebKit's click can follow the touch by tens of milliseconds,
    /// so beside a link wait to see whether it takes this tap. Elsewhere, which
    /// is nearly every page turn, answer at once from the cached link rects.
    private func linkClaimsTap(at point: CGPoint, begunAt: ContinuousClock.Instant) async -> Bool {
        if linkTapGuard.claims(tapBegunAt: begunAt) { return true }
        var near = cachedNearLink(point)
        if near == nil {
            // No rects for this layout yet: ask the page.
            let asked = await boundNavigator?.evaluateJavaScript(ReaderLinkTapGuard.nearLinkScript(at: point))
            if case let .success(value) = asked { near = value as? Bool }
        }
        if near == true {
            let deadline = ContinuousClock.now + ReaderLinkTapGuard.grace
            while !linkTapGuard.claims(tapBegunAt: begunAt), ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        return linkTapGuard.claims(tapBegunAt: begunAt)
    }

    /// Whether a link is within reach of a tap, or nil if the cache cannot say.
    private func cachedNearLink(_ point: CGPoint) -> Bool? {
        guard let root = boundNavigator?.view, let links = linkRects,
              let webView = Self.pageWebView(in: root),
              links.describes(webView, size: webView.bounds.size, contentSize: webView.scrollView.contentSize)
        else { return nil }
        return links.isNearLink(webView.scrollView.convert(point, from: root))
    }

    /// Measures the links of the chapter on screen. Call when it loads, settles
    /// or re-lays out. `delay` waits for repagination first.
    func refreshLinkRects(after delay: Duration = .zero) {
        Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let root = self?.boundNavigator?.view,
                  let webView = Self.pageWebView(in: root) else { return }
            let size = webView.bounds.size
            let contentSize = webView.scrollView.contentSize
            webView.evaluateJavaScript(ReaderLinkRects.script) { [weak self, weak webView] value, _ in
                guard let self, let webView, webView.bounds.size == size,
                      webView.scrollView.contentSize == contentSize else { return }
                linkRects = ReaderLinkRects(
                    scriptResult: value, page: webView, size: size, contentSize: contentSize,
                    offset: webView.scrollView.contentOffset)
            }
        }
    }

    /// Forgets the rects now (a re-layout can keep every size the same) and
    /// measures again once the page has repaginated.
    func remeasureLinkRects() {
        linkRects = nil
        refreshLinkRects(after: .milliseconds(600))
    }

    /// The web view under the middle of the reader; Readium keeps the
    /// neighbouring chapters' web views off screen.
    static func pageWebView(in root: UIView) -> WKWebView? {
        var pending = [root]
        while let view = pending.popLast() {
            if let webView = view as? WKWebView {
                let frame = webView.convert(webView.bounds, to: root)
                if frame.contains(CGPoint(x: root.bounds.midX, y: root.bounds.midY)) { return webView }
            } else {
                pending.append(contentsOf: view.subviews)
            }
        }
        return nil
    }

    private func openImage(
        _ source: EPUBViewerImage.Source,
        size: CGSize,
        in navigator: EPUBNavigatorViewController
    ) {
        guard imageLoadTask == nil, canPresentImageViewer(in: navigator) else { return }
        let location = navigator.currentLocation
        let publication = navigator.publication
        imageLoadTask = Task { [weak self, weak navigator] in
            defer {
                // Cancellation clears the slot immediately. A newer tap may already own it.
                if !Task.isCancelled { self?.imageLoadTask = nil }
            }
            let image = await EPUBViewerImage.load(source, size: size, from: publication)
            guard !Task.isCancelled, let self else { return }
            guard let image, let navigator, boundNavigator === navigator,
                  canPresentImageViewer(in: navigator), navigator.currentLocation == location,
                  navigator.currentSelection == nil, !ReaderTapZoneRouter.isSuppressed(),
                  !isDrawModeActive else { return }

            // Task 0152 r1 #5: dimmed with the page in the Dark theme (the
            // page's low-light style is active exactly then).
            navigator.present(
                EPUBImageViewerController(image: image, lowLight: lowLight.style.isActive), animated: true)
        }
    }

    private func canPresentImageViewer(in navigator: EPUBNavigatorViewController) -> Bool {
        guard navigator.viewIfLoaded?.window != nil else { return false }
        return sequence(first: navigator as UIViewController, next: { $0.parent }).allSatisfy {
            $0.presentedViewController == nil && !$0.isBeingDismissed
        }
    }
}

enum EPUBReaderTapAction: Equatable {
    case openImage
    case reader(TapAction)

    static func resolve(
        at point: CGPoint, viewport: CGRect, imageFrame: CGRect?, isChromeVisible: Bool
    ) -> Self {
        guard viewport.width > 0, viewport.height > 0,
              point.x.isFinite, point.y.isFinite else { return .reader(.none) }
        let x = point.x - viewport.minX
        let zone = TapZoneConfig.zone(atX: x, totalWidth: viewport.width)
        let zoneAction = ReaderTapZoneRouter.action(x: x, totalWidth: viewport.width, layout: .paged)
        if let imageFrame {
            // Images in the side thirds always leave the page-turn targets available.
            if zone != .center { return .reader(zoneAction) }
            let visible = viewport.intersection(imageFrame)
            let coverage = (visible.width / viewport.width) * (visible.height / viewport.height)
            // Keep the center HUD toggle on image-dominated pages, and ignore inline ornaments.
            guard visible.contains(point), visible.width >= 48, visible.height >= 48 else {
                return .reader(isChromeVisible ? .toggleChrome : zoneAction)
            }
            if isChromeVisible || coverage < 0.8 {
                return .openImage
            }
        }
        return .reader(isChromeVisible ? .toggleChrome : zoneAction)
    }
}

/// Image data is drawn independently of the book's active web document.
struct EPUBViewerImage {
    enum Source {
        case resource(RelativeURL, isSVG: Bool, label: String?)
        case svg(String, label: String?)

        init?(_ element: any ContentElement) {
            switch element {
            case let image as ImageContentElement:
                guard image.embeddedLink.href.utf8.count <= 4_096,
                      let href = AnyURL(string: image.embeddedLink.href)?.relativeURL else { return nil }
                self = .resource(
                    href, isSVG: image.embeddedLink.mediaType?.matches(.svg) == true
                        || href.url.pathExtension.lowercased() == "svg",
                    label: Self.label(image.text)
                )
            case let image as SVGContentElement:
                self = .svg(image.svg, label: Self.label(image.text))
            default:
                return nil
            }
        }

        private static func label(_ text: String?) -> String? {
            text.map { String($0.prefix(256)) }
        }
    }

    enum Content {
        case bitmap(UIImage)
        case svg(Data)
    }

    let content: Content
    let size: CGSize
    let label: String?

    @MainActor
    static func load(_ source: Source, size: CGSize, from publication: Publication) async -> Self? {
        let size = size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
            ? size : CGSize(width: 1, height: 1)
        switch source {
        case let .svg(markup, label):
            guard markup.utf8.count <= 2_000_000 else { return nil }
            return Self(content: .svg(Data(markup.utf8)), size: size, label: label)
        case let .resource(href, isSVG, label):
            let byteLimit: UInt64 = isSVG ? 2_000_000 : 24_000_000
            guard let resource = publication.get(href),
                  case let .success(estimatedLength) = await resource.estimatedLength() else { return nil }
            // ZIPFoundation requires an in-bounds range for packaged resources.
            let length = estimatedLength ?? byteLimit + 1
            guard length > 0, estimatedLength == nil || length <= byteLimit,
                  case let .success(data) = await resource.read(range: 0..<length),
                  !data.isEmpty, data.count <= byteLimit, !Task.isCancelled else { return nil }
            if isSVG {
                return Self(content: .svg(data), size: size, label: label)
            }
            guard !Task.isCancelled else { return nil }
            return await decodeBitmap(data, label: label)
        }
    }

    // ImageIO downsamples during decode and applies embedded orientation.
    nonisolated private static func decodeBitmap(_ data: Data, label: String?) async -> Self? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double,
              width > 0, height > 0, width * height <= 100_000_000,
              let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4_096
              ] as CFDictionary) else { return nil }

        let image = UIImage(cgImage: bitmap)
        return Self(content: .bitmap(image), size: image.size, label: label)
    }
}
#endif
