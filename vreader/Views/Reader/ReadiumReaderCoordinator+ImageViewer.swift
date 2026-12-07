#if canImport(UIKit)
import UIKit
import ImageIO
@_spi(ExperimentalTargetElement) import ReadiumNavigator
@preconcurrency import ReadiumShared

extension ReadiumReaderCoordinator {
    func observeReaderTaps(on navigator: EPUBNavigatorViewController) {
        // The legacy delegate tap receives only the point. Observe the same
        // activation with its content target so each tap takes a single route.
        readerTapObserver = navigator.addObserver(.activate { [weak self] event in
            self?.handleReaderTap(event) ?? false
        })
    }

    func cancelImageLoad() {
        imageLoadTask?.cancel()
        imageLoadTask = nil
    }

    func dismissChromeOnPageTap() -> Bool {
        guard InkDrawModeGestureGate.allowsOverlayDismiss(
            isDrawModeActive: isDrawModeActive, isChromeVisible: isChromeVisible
        ) else { return false }
        if !ReaderTapZoneRouter.isSuppressed() {
            NotificationCenter.default.post(name: .readerContentTapped, object: nil)
        }
        return true
    }

    private func handleReaderTap(_ event: PointerEvent) -> Bool {
        guard InkDrawModeGestureGate.allowsPageTurnTap(isDrawModeActive: isDrawModeActive),
              let navigator = boundNavigator else { return false }

        if let target = event.targetElement,
           let source = EPUBViewerImage.Source(target.content) {
            guard navigator.currentSelection == nil, !ReaderTapZoneRouter.isSuppressed() else { return false }
            openImage(source, size: target.frame.size, in: navigator)
            return true
        }

        cancelImageLoad()
        if dismissChromeOnPageTap() { return true }
        let width = navigator.view.bounds.width
        guard width > 0 else { return false }
        ReaderTapZoneRouter.dispatch(x: event.location.x, totalWidth: width, layout: .paged)
        return false
    }

    private func openImage(
        _ source: EPUBViewerImage.Source,
        size: CGSize,
        in navigator: EPUBNavigatorViewController
    ) {
        guard imageLoadTask == nil, navigator.presentedViewController == nil else { return }
        let location = navigator.currentLocation
        imageLoadTask = Task { [weak self, weak navigator] in
            guard let publication = navigator?.publication else { return }
            let image = await EPUBViewerImage.load(source, size: size, from: publication)
            guard !Task.isCancelled, let self else { return }
            imageLoadTask = nil
            guard let image, let navigator, boundNavigator === navigator,
                  navigator.isViewLoaded, navigator.view.window != nil,
                  navigator.presentedViewController == nil, navigator.currentLocation == location,
                  navigator.currentSelection == nil, !ReaderTapZoneRouter.isSuppressed(),
                  !isDrawModeActive else { return }

            navigator.present(EPUBImageViewerController(image: image), animated: true)
        }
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
