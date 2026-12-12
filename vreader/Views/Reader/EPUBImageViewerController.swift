#if canImport(UIKit)
import AVFoundation
import UIKit
import WebKit

@MainActor
final class EPUBImageViewerController: UIViewController, UIScrollViewDelegate {
    private let image: EPUBViewerImage
    private let scrollView = UIScrollView()
    private let imageView: UIView
    private var viewportSize: CGSize = .zero
    /// Task 0152 r1 #5: dims the image and its controls with the screen (Dark theme).
    private let lowLightOverlay: LowLightOverlayView
    #if DEBUG
    private let reportsScrollOffset = ProcessInfo.processInfo.arguments.contains("--uitesting")
    #endif

    init(image: EPUBViewerImage, lowLight: Bool = false) {
        self.image = image
        lowLightOverlay = LowLightOverlayView(isActive: lowLight)
        switch image.content {
        case let .bitmap(bitmap):
            let view = UIImageView(image: bitmap)
            view.contentMode = .scaleAspectFit
            imageView = view
        case let .svg(data):
            let configuration = WKWebViewConfiguration()
            configuration.defaultWebpagePreferences.allowsContentJavaScript = false
            configuration.websiteDataStore = .nonPersistent()
            let view = WKWebView(frame: .zero, configuration: configuration)
            view.isOpaque = false
            view.backgroundColor = .clear
            view.scrollView.isScrollEnabled = false
            view.isUserInteractionEnabled = false
            // Render book markup as an image in a self-contained document.
            view.loadHTMLString("""
                <!doctype html>
                <meta name="viewport" content="width=device-width, initial-scale=1">
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
                <style>html,body { margin:0; width:100%; height:100%; overflow:hidden }
                img { display:block; width:100%; height:100%; object-fit:contain }</style>
                <img src="data:image/svg+xml;base64,\(data.base64EncodedString())">
                """, baseURL: nil)
            imageView = view
        }

        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.accessibilityViewIsModal = true
        view.accessibilityIdentifier = "epubImageViewer"

        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 5
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(imageView)
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .image
        imageView.accessibilityIdentifier = "epubViewerImage"
        imageView.accessibilityLabel = image.label ?? "Book image"

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(zoomOnDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark"), for: .normal)
        close.tintColor = .white
        close.backgroundColor = UIColor(white: 0.15, alpha: 0.95)
        close.layer.cornerRadius = 22
        close.accessibilityLabel = "Close image"
        close.accessibilityIdentifier = "epubImageViewerClose"
        close.addTarget(self, action: #selector(closeViewer), for: .touchUpInside)
        close.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(close)
        // Last, so it covers the image and the close button; it takes no touches.
        lowLightOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(lowLightOverlay)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            close.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
            lowLightOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            lowLightOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            lowLightOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            lowLightOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = scrollView.bounds.size
        guard size != viewportSize, size.width > 0, size.height > 0 else { return }
        viewportSize = size
        scrollView.setZoomScale(1, animated: false)
        let fitted = AVMakeRect(aspectRatio: image.size, insideRect: CGRect(origin: .zero, size: size))
        imageView.frame = CGRect(origin: .zero, size: fitted.size)
        scrollView.contentSize = fitted.size
        centerImage()
        scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)
        #if DEBUG
        scrollViewDidScroll(scrollView)
        #endif
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImage()
    }

    #if DEBUG
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if reportsScrollOffset {
            imageView.accessibilityValue = String(Double(scrollView.contentOffset.x))
        }
    }
    #endif

    private func centerImage() {
        let x = max(0, (scrollView.bounds.width - scrollView.contentSize.width) / 2)
        let y = max(0, (scrollView.bounds.height - scrollView.contentSize.height) / 2)
        scrollView.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    @objc private func zoomOnDoubleTap(_ gesture: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.01 {
            scrollView.setZoomScale(1, animated: true)
            return
        }
        let point = gesture.location(in: imageView)
        guard imageView.bounds.contains(point) else { return }
        let width = scrollView.bounds.width / 3
        let height = scrollView.bounds.height / 3
        scrollView.zoom(to: CGRect(x: point.x - width / 2, y: point.y - height / 2,
                                   width: width, height: height), animated: true)
    }

    override func accessibilityPerformEscape() -> Bool {
        closeViewer()
        return true
    }

    @objc private func closeViewer() {
        dismiss(animated: true)
    }
}
#endif
