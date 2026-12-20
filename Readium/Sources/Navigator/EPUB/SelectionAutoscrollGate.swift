//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import ObjectiveC
import UIKit
import WebKit

/// Shpindle 0239: lets a web view switch off WebKit's text-selection autoscroll.
///
/// While a selection is dragged near the edge of a web view, UIKit's text
/// interaction asks WebKit's content view (`WKContentView`, private) to
/// autoscroll (`startAutoscroll:` or `autoscrollToPoint:`). The web process
/// then scrolls its main frame every 50 ms, which in a paginated chapter slid
/// the page across columns, a few points at a time. WebKit has no setting for
/// it, so the gate replaces those two methods once, for the class, and asks
/// the web view's own policy each time. A web view without a policy, or whose
/// policy says yes, autoscrolls as before.
///
/// If a later iOS renames the methods, `install` finds nothing to replace and
/// returns false; the spread's scroll clamp (`SelectionDragPager`) still keeps
/// a selection drag from moving the page.
@MainActor
enum SelectionAutoscrollGate {
    /// Asked on each autoscroll request of one web view.
    final class Policy: NSObject {
        let allowsAutoscroll: @MainActor () -> Bool

        init(allowsAutoscroll: @escaping @MainActor () -> Bool) {
            self.allowsAutoscroll = allowsAutoscroll
        }
    }

    private static var policyKey: UInt8 = 0
    /// Methods already replaced (a subclass finds its superclass's method).
    private static var gatedMethods: Set<OpaquePointer> = []
    /// The selectors UIKit calls to start a selection autoscroll.
    static let selectorNames = ["startAutoscroll:", "autoscrollToPoint:"]

    /// Gives `webView` the policy, replacing its content view's autoscroll
    /// methods first if this is the first such view. Returns whether at least
    /// one method is gated.
    @discardableResult
    static func install(on webView: WKWebView, policy: Policy) -> Bool {
        guard let contentView = contentView(of: webView) else { return false }
        objc_setAssociatedObject(contentView, &policyKey, policy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return gate(type(of: contentView))
    }

    /// WebKit's content view: the scroll view's subview that takes text input.
    static func contentView(of webView: WKWebView) -> UIView? {
        webView.scrollView.subviews.first { $0 is UITextInput }
    }

    private static func gate(_ cls: AnyClass) -> Bool {
        var gatedAny = false
        for name in selectorNames {
            let selector = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(cls, selector) else { continue }
            if gatedMethods.contains(method) {
                gatedAny = true
                continue
            }
            // Both selectors take one CGPoint and return nothing.
            guard method_getNumberOfArguments(method) == 3 else { continue }
            typealias Original = @convention(c) (AnyObject, Selector, CGPoint) -> Void
            let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
            let replacement: @convention(block) (AnyObject, CGPoint) -> Void = { view, point in
                let allowed = MainActor.assumeIsolated { allowsAutoscroll(view) }
                if allowed {
                    original(view, selector, point)
                }
            }
            method_setImplementation(method, imp_implementationWithBlock(replacement))
            gatedMethods.insert(method)
            gatedAny = true
        }
        return gatedAny
    }

    private static func allowsAutoscroll(_ view: AnyObject) -> Bool {
        guard let policy = objc_getAssociatedObject(view, &policyKey) as? Policy else { return true }
        return policy.allowsAutoscroll()
    }
}
