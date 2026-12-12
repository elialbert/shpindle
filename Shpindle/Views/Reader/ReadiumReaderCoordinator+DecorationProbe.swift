// Purpose: DEBUG-only spy for task 0053. Counts decoration elements removed from
// the visible page and shows the count in an accessibility label, so a UI test
// can prove that page turns never rebuild a highlight. Off unless launched with
// `launchArgument`.
//
// @coordinates-with: ReadiumReaderCoordinator.swift,
//   Task0053HighlightPageTurnTests.swift

#if DEBUG && canImport(UIKit)
import UIKit
import ReadiumNavigator

extension ReadiumReaderCoordinator {
    private enum DecorationProbe {
        static let launchArgument = "--decoration-removal-probe"
        static let identifier = "decorationRemovalProbe"
        /// Installs the observer once per document, then reports.
        static let script = """
        (function(){if(window.__removals===undefined){window.__removals=0;
        new MutationObserver(function(ms){ms.forEach(function(m){m.removedNodes.forEach(function(n){
        if(n.dataset&&(n.dataset.group||n.dataset.style))window.__removals++;});});})
        .observe(document.body,{subtree:true,childList:true});}
        return 'page='+location.pathname+'@'+Math.round(window.scrollX)
        +' height='+window.innerHeight+' removals='+window.__removals
        +' highlights='+document.querySelectorAll('[data-style=highlight]').length;})()
        """
    }

    func startDecorationProbeIfRequested(on navigator: EPUBNavigatorViewController) {
        guard ProcessInfo.processInfo.arguments.contains(DecorationProbe.launchArgument),
              let window = navigator.view.window,
              !window.subviews.contains(where: { $0.accessibilityIdentifier == DecorationProbe.identifier })
        else { return }
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        label.accessibilityIdentifier = DecorationProbe.identifier
        label.textColor = .clear
        window.addSubview(label)
        Task { @MainActor [weak navigator] in
            while let visible = navigator, visible.view.window != nil {
                if case let .success(value) = await visible.evaluateJavaScript(DecorationProbe.script) {
                    label.text = value as? String
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            label.removeFromSuperview()
        }
    }
}
#endif
