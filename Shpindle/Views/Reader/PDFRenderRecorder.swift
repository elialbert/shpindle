// Purpose: DEBUG-only recorder of what the PDF reader shows, for the render
// harness (task 0170). With `SHPINDLE_RENDER_LOG` set, it writes a JSON line
// whenever the PDF view's document, current page, scroll offset or zoom
// changes, so a test can prove a brightness change neither reloaded the
// document nor moved the page.
//
// Key decisions:
// - Samples per screen frame (CADisplayLink) and writes only on change, like
//   `ReaderRenderRecorder`; it observes and never touches the view.
// - `doc` counts distinct `PDFDocument` instances seen, starting at 1: a
//   reload shows as 2.
//
// @coordinates-with: PDFViewBridge.swift (attach),
//   ShpindleUITests/Reader/ReaderRenderPDFLowLightTests.swift

#if DEBUG

import PDFKit
import UIKit

@MainActor
final class PDFRenderRecorder: NSObject {
    private weak var pdfView: PDFView?
    private let output: FileHandle
    private let openedAt = CACurrentMediaTime()
    private var link: CADisplayLink?
    private var lastLine = ""
    private var lastDocument: ObjectIdentifier?
    private var docCount = 0
    /// Retains the recorder for as long as its view lives.
    private static var live: [ObjectIdentifier: PDFRenderRecorder] = [:]

    static func attach(to pdfView: PDFView) {
        guard let path = ProcessInfo.processInfo.environment["SHPINDLE_RENDER_LOG"] else { return }
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        guard let output = FileHandle(forWritingAtPath: path) else { return }
        let recorder = PDFRenderRecorder(pdfView: pdfView, output: output)
        live[ObjectIdentifier(pdfView)] = recorder
    }

    private init(pdfView: PDFView, output: FileHandle) {
        self.pdfView = pdfView
        self.output = output
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(sample))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private static func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        for sub in view.subviews { if let found = scrollView(in: sub) { return found } }
        return nil
    }

    @objc private func sample() {
        guard let pdfView else { return finish() }
        guard let document = pdfView.document else { return }
        let id = ObjectIdentifier(document)
        if id != lastDocument { lastDocument = id; docCount += 1 }
        let page = pdfView.currentPage.map { document.index(for: $0) } ?? -1
        let offset = Self.scrollView(in: pdfView)?.contentOffset.y ?? -1
        let line: [String: Any] = [
            "event": "pdf", "doc": docCount, "page": page, "pages": document.pageCount,
            "offsetY": (offset * 10).rounded() / 10,
            "scale": (Double(pdfView.scaleFactor) * 1000).rounded() / 1000,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]),
              case let text = String(decoding: data, as: UTF8.self), text != lastLine else { return }
        lastLine = text
        var stamped = line
        stamped["t"] = ((CACurrentMediaTime() - openedAt) * 1000).rounded() / 1000
        guard let out = try? JSONSerialization.data(withJSONObject: stamped, options: [.sortedKeys]) else { return }
        // Task 0209: memory marks append to the same log between these lines;
        // writing from the handle's own offset overwrote them (and the library line).
        _ = try? output.seekToEnd()
        output.write(out + Data("\n".utf8))
    }

    private func finish() {
        link?.invalidate()
        link = nil
        try? output.close()
        if let key = Self.live.first(where: { $0.value === self })?.key { Self.live[key] = nil }
    }
}

#endif
