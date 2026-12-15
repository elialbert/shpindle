// Purpose: Task 0152 — wires `EPUBLowLightInjector` (links / images follow the
// low-light rule) into the Readium coordinator: install per spine web view,
// live updates from the representable, a re-assert per rendered spread, and the
// DEBUG render-log probe.
//
// @coordinates-with: EPUBLowLightInjector.swift, ReadiumNavigatorRepresentable.swift,
//   ReadiumReaderCoordinator+Transparency.swift (setupUserScripts)

#if canImport(UIKit)
import UIKit
import WebKit
import ReadiumNavigator

extension ReadiumReaderCoordinator {

    var lowLightStyle: EPUBLowLightStyle { lowLight.style }

    /// Live change: every loaded spine web view (and its frames) gets the new values.
    func setLowLightStyle(_ style: EPUBLowLightStyle) {
        guard lowLight.update(style, in: boundNavigator?.view) else { return }
        #if DEBUG
        recordLowLightForTests()
        #endif
    }

    /// A spread just rendered: assert the current values into it.
    func syncLowLightStyle() {
        guard let navigator = boundNavigator else { return }
        let js = EPUBLowLightInjector.applyJS(lowLight.style)
        Task { @MainActor [weak self] in
            _ = await navigator.evaluateJavaScript(js)
            #if DEBUG
            self?.recordLowLightForTests()
            #endif
        }
    }

    #if DEBUG
    /// Task 0152 render test: what the visible page computes for its first link
    /// (colour) and first image (filter brightness, 1 when unfiltered), plus a
    /// per-document id that a reload would change. Task 0224: and the computed
    /// filter of every fixture element whose id starts `rr-`.
    static let lowLightProbeScript = """
    (function(){if(!window.__vrDocId){window.__vrDocId=String(Math.random()).slice(2);}\
    var a=document.querySelector('a[href]');var i=document.querySelector('img');\
    var m=i?/brightness\\(([0-9.]+)\\)/.exec(getComputedStyle(i).filter):null;\
    var g=document.querySelector('[data-group] :not(:has(*))');\
    var gm=g?/brightness\\(([0-9.]+)\\)/.exec(getComputedStyle(g).filter):null;\
    var fs={},fe=document.querySelectorAll('[id^="rr-"]');\
    for(var k=0;k<fe.length;k++){fs[fe[k].id]=getComputedStyle(fe[k]).filter;}\
    return JSON.stringify({link:a?getComputedStyle(a).color:'',\
    image:i?(m?parseFloat(m[1]):1):-1,highlight:g?(gm?parseFloat(gm[1]):1):-1,doc:window.__vrDocId,filters:fs});})()
    """

    func recordLowLightForTests() {
        guard ReaderRenderRecorder.isRecording, let navigator = boundNavigator else { return }
        Task { @MainActor in
            guard case let .success(value) = await navigator.evaluateJavaScript(Self.lowLightProbeScript),
                  let json = value as? String, let data = json.data(using: .utf8),
                  let probe = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            ReaderRenderRecorder.lowLight(
                link: probe["link"] as? String ?? "",
                image: (probe["image"] as? NSNumber)?.doubleValue ?? -1,
                highlight: (probe["highlight"] as? NSNumber)?.doubleValue ?? -1,
                doc: probe["doc"] as? String ?? "",
                filters: probe["filters"] as? [String: String] ?? [:])
        }
    }
    #endif
}

#endif
