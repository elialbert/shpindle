import Testing
import os
import UIKit
@testable import Shpindle

@Suite("OpenSnapshotStore")
struct OpenSnapshotStoreTests {
    private func makeStore() -> OpenSnapshotStore {
        OpenSnapshotStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("snap-\(UUID().uuidString)", isDirectory: true))
    }

    private static func key(
        book: String = "book:1", href: String = "ch1.xhtml", progression: Double = 0.5,
        theme: String = "light", fontSize: Double = 17, lineSpacing: Double = 1.5,
        family: String = "literata", cjk: Bool = false,
        size: CGSize = CGSize(width: 393, height: 760), sizeClass: Int = 1
    ) -> OpenSnapshotKey {
        OpenSnapshotKey(
            book: book, href: href, progression: progression, theme: theme, fontFamily: family,
            fontSize: fontSize, lineSpacing: lineSpacing, cjkSpacing: cjk,
            size: size, scale: 3, sizeClass: sizeClass)
    }

    private func image(_ side: CGFloat = 200) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image {
            UIColor.orange.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
    }

    @Test func returnsPictureForTheSameKey() {
        let store = makeStore()
        #expect(store.save(image(), key: Self.key()))
        #expect(store.load(Self.key()) != nil)
    }

    @Test func missWhenNothingStored() {
        #expect(makeStore().load(Self.key()) == nil)
    }

    @Test(arguments: [
        ("other book", Self.key(book: "book:2")),
        ("chapter", Self.key(href: "ch2.xhtml")),
        ("position", Self.key(progression: 0.6)),
        ("theme", Self.key(theme: "dark")),
        ("font size", Self.key(fontSize: 18)),
        ("line spacing", Self.key(lineSpacing: 1.6)),
        ("font family", Self.key(family: "georgia")),
        ("cjk spacing", Self.key(cjk: true)),
        ("rotation", Self.key(size: CGSize(width: 760, height: 393))),
    ])
    func missWhenWhatPlacesTheTextDiffers(_ changed: (String, OpenSnapshotKey)) {
        let store = makeStore()
        store.save(image(), key: Self.key())
        #expect(store.load(changed.1) == nil, "\(changed.0) must invalidate")
    }

    /// Task 0214: a miss names the fields that differ (names only, for the log).
    @Test func missNamesTheDifferingFields() {
        let store = makeStore()
        store.save(image(), key: Self.key())
        guard case .miss(let fields) = store.lookup(Self.key(progression: 0.6, fontSize: 18)) else {
            Issue.record("expected a miss")
            return
        }
        #expect(fields == ["progression", "fontSize"])
        guard case .none = makeStore().lookup(Self.key()) else {
            Issue.record("nothing stored is not a miss")
            return
        }
    }

    /// Task 0214: what only shades or sharpens the same page no longer hides the
    /// picture (6 of 8 cold restores missed on the exact key).
    @Test func toleratesWhatDoesNotMoveTheText() {
        func k(scale: CGFloat = 3, sizeClass: Int = 1, offset: Double = 0, factor: Double = 1) -> OpenSnapshotKey {
            OpenSnapshotKey(
                book: "b", href: "h", progression: 0.1, theme: "dark", fontFamily: "f",
                fontSize: 17, lineSpacing: 1.5, cjkSpacing: false,
                size: CGSize(width: 10, height: 10), scale: scale, sizeClass: sizeClass,
                textBrightnessOffset: offset, lowLightFactor: factor)
        }
        let store = makeStore()
        #expect(store.save(image(), key: k()))
        #expect(store.load(k(scale: 2)) != nil)
        #expect(store.load(k(sizeClass: 2)) != nil)
        #expect(store.load(k(offset: 0.2)) != nil)
        #expect(store.load(k(factor: 0.5)) != nil)
        #expect(k(factor: 0.5).toleratedDifferences(from: k()) == ["lowLight"])
    }

    @Test func newPictureReplacesTheOldOne() {
        let store = makeStore()
        store.save(image(), key: Self.key())
        store.save(image(), key: Self.key(progression: 0.7))
        #expect(store.load(Self.key()) == nil)
        #expect(store.load(Self.key(progression: 0.7)) != nil)
    }

    @Test func removeEvictsTheBook() {
        let store = makeStore()
        store.save(image(), key: Self.key())
        store.remove(book: "book:1")
        #expect(store.load(Self.key()) == nil)
    }

    @Test func largePictureStaysUnderTheLimit() throws {
        let store = makeStore()
        // Noise does not compress; the quality has to drop or the save be refused.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let noisy = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 1600), format: format).image { ctx in
            for _ in 0..<4000 {
                UIColor(red: .random(in: 0...1), green: .random(in: 0...1), blue: .random(in: 0...1), alpha: 1).setFill()
                ctx.fill(CGRect(x: .random(in: 0...790), y: .random(in: 0...1590), width: 10, height: 10))
            }
        }
        if store.save(noisy, key: Self.key()) {
            let name = try #require(FileManager.default.contentsOfDirectory(atPath: store.directory.path)
                .first { $0.hasSuffix(".jpg") })
            let size = try FileManager.default.attributesOfItem(
                atPath: store.directory.appendingPathComponent(name).path)[.size] as? Int ?? .max
            #expect(size <= OpenSnapshotStore.maxBytes)
        } else {
            #expect(store.load(Self.key()) == nil)
        }
    }

    @Test func progressionIsClamped() {
        #expect(Self.key(progression: 1.5) == Self.key(progression: 1.0))
        #expect(Self.key(progression: -1) == Self.key(progression: 0))
    }

    @Test func customBackgroundInvalidates() {
        func k(_ bg: Bool) -> OpenSnapshotKey {
            OpenSnapshotKey(
                book: "b", href: "h", progression: 0.1, theme: "light", fontFamily: "f",
                fontSize: 17, lineSpacing: 1.5, cjkSpacing: false,
                size: CGSize(width: 10, height: 10), scale: 3, sizeClass: 1, customBackground: bg)
        }
        let store = makeStore()
        #expect(store.save(image(), key: k(false)))
        #expect(store.load(k(true)) == nil)
        #expect(store.load(k(false)) != nil)
    }

    @MainActor
    @Test func captureOfAnotherSizeIsNotKept() {
        let store = makeStore()
        let model = OpenSnapshotModel(store: store)
        let key = Self.key(size: CGSize(width: 200, height: 200))
        model.capture = { (self.image(200), CGSize(width: 200, height: 230)) }
        model.captureNow(key: key)
        #expect(model.lastSavedKey == nil)
        #expect(store.load(key) == nil)
    }

    @MainActor
    @Test func captureOfTheRightSizeIsKeptOnceAndOffMain() async throws {
        let store = makeStore()
        let model = OpenSnapshotModel(store: store)
        let key = Self.key(size: CGSize(width: 200, height: 200))
        var calls = 0
        model.capture = { calls += 1; return (self.image(200), CGSize(width: 200, height: 200)) }
        model.captureNow(key: key)
        model.captureNow(key: key)
        #expect(calls == 1)
        for _ in 0..<50 where store.load(key) == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(store.load(key) != nil)
    }

    @MainActor
    @Test func sameKeyCapturesAgainAfterContentChanged() {
        let model = OpenSnapshotModel(store: makeStore())
        let key = Self.key(size: CGSize(width: 200, height: 200))
        var calls = 0
        model.capture = { calls += 1; return (self.image(200), CGSize(width: 200, height: 200)) }
        model.captureNow(key: key)
        model.captureNow(key: key)
        #expect(calls == 1)
        model.contentChanged()
        model.captureNow(key: key)
        #expect(calls == 2)
    }

    @Test func textBrightnessIsKeptInTheKey() {
        func k(_ offset: Double) -> OpenSnapshotKey {
            OpenSnapshotKey(
                book: "b", href: "h", progression: 0.1, theme: "dark", fontFamily: "f",
                fontSize: 17, lineSpacing: 1.5, cjkSpacing: false,
                size: CGSize(width: 10, height: 10), scale: 3, sizeClass: 1, textBrightnessOffset: offset)
        }
        #expect(k(0.2) != k(0))
        #expect(k(0.2) == k(0.2001))
    }

    /// Task 0152: the open never flashes an undimmed page. Task 0214: a picture
    /// taken brighter than now is shown re-dimmed instead of not at all; one taken
    /// darker is shown as it is.
    @Test func lowLightRedimsInsteadOfMissing() {
        func k(_ factor: Double) -> OpenSnapshotKey {
            OpenSnapshotKey(
                book: "b", href: "h", progression: 0.1, theme: "dark", fontFamily: "f",
                fontSize: 17, lineSpacing: 1.5, cjkSpacing: false,
                size: CGSize(width: 10, height: 10), scale: 3, sizeClass: 1, lowLightFactor: factor)
        }
        let store = makeStore()
        #expect(store.save(image(), key: k(1)))
        let night = k(LowLight.factor(screenBrightness: 0))
        guard case .hit(_, let redim) = store.lookup(night) else {
            Issue.record("a brighter picture must still be shown")
            return
        }
        // Black at 1 - now/then shows the picture at the night's step.
        #expect(abs(redim - (1 - Double(night.lowLight) / 20)) < 0.0001)
        #expect(redim >= 0.5)  // 0215: night factor ~0.49 quantizes to step 10/20
        guard case .hit(_, let none) = store.lookup(k(1)) else { Issue.record("same step"); return }
        #expect(none == 0)
        #expect(store.save(image(), key: night))
        guard case .hit(_, let darker) = store.lookup(k(1)) else { Issue.record("darker picture"); return }
        #expect(darker == 0)
        #expect(k(0.5) == k(0.51))
        #expect(k(.nan) == k(1))
    }

    @MainActor
    @Test func captureIsSkippedWithASelection() {
        let model = OpenSnapshotModel(store: makeStore())
        let key = Self.key(size: CGSize(width: 200, height: 200))
        var calls = 0
        model.capture = { calls += 1; return (self.image(200), CGSize(width: 200, height: 200)) }
        model.hasSelection = { true }
        model.captureNow(key: key)
        #expect(calls == 0)
        #expect(model.lastSavedKey == nil)
        model.hasSelection = { false }
        model.captureNow(key: key)
        #expect(calls == 1)
    }

    @MainActor
    @Test func sizeChangeAfterShowingDismissesThePicture() {
        let store = makeStore()
        let key = Self.key(size: CGSize(width: 200, height: 200))
        store.save(image(200), key: key)
        let model = OpenSnapshotModel(store: store)
        model.prepare { size in Self.key(size: size) }
        model.updateSize(CGSize(width: 200, height: 200))
        #expect(model.image != nil)
        model.updateSize(CGSize(width: 200, height: 200.4))
        #expect(model.image != nil)
        model.updateSize(CGSize(width: 300, height: 200))
        #expect(model.image == nil)
    }

    /// Bounded wait, in a sync function (semaphores cannot be waited on in async code).
    private static func await(_ s: DispatchSemaphore) -> Bool { s.wait(timeout: .now() + 10) == .success }

    @MainActor
    @Test func latestCaptureWinsAcrossModelsWhenAnEarlierSaveIsSlow() async {
        // Capture identity = the picture's side length (10 for the first, 20 for the second).
        let written = OSAllocatedUnfairLock(initialState: [Int]())
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        // Saves queue per book for the whole process, and finishing one needs the main
        // actor, which this test blocks below. A book of its own keeps it from waiting
        // behind a save another test left pending.
        let key = Self.key(book: "book:slow-first-save", size: CGSize(width: 200, height: 200))
        func model(side: CGFloat, slow: Bool) -> OpenSnapshotModel {
            let m = OpenSnapshotModel(store: makeStore())
            m.capture = { (self.image(side), CGSize(width: 200, height: 200)) }
            m.saveImpl = { image, _ in
                if slow {
                    entered.signal()
                    _ = gate.wait(timeout: .now() + 10)
                }
                written.withLock { $0.append(Int(image.size.width)) }
            }
            return m
        }
        let first = model(side: 10, slow: true)
        first.captureNow(key: key)
        #expect(Self.await(entered), "first write must start")
        // The reader is reopened: a new model saves the same book while the first write is pending.
        let second = model(side: 20, slow: false)
        second.captureNow(key: key)
        gate.signal()
        await second.waitForSaves()
        await first.waitForSaves()
        #expect(written.withLock { $0 } == [10, 20])
    }

    @MainActor
    @Test func latestCapturePictureIsTheOneOnDisk() async {
        let store = makeStore()
        let model = OpenSnapshotModel(store: store)
        let key = Self.key(size: CGSize(width: 200, height: 200))
        var colors: [UIColor] = [.red, .blue]
        model.capture = {
            let c = colors.removeFirst()
            let f = UIGraphicsImageRendererFormat(); f.scale = 1
            let img = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 200), format: f).image {
                c.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
            }
            return (img, CGSize(width: 200, height: 200))
        }
        model.captureNow(key: key)
        model.contentChanged()
        model.captureNow(key: key)
        await model.waitForSaves()
        guard let shown = store.load(key), let cg = shown.cgImage else {
            Issue.record("no picture"); return
        }
        var rgba = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(rgba[2] > 150 && rgba[0] < 100, "the second (blue) capture must be on disk")
    }

    @Test func legacyKeyWithoutTextBrightnessMissesThenIsReplaced() throws {
        let store = makeStore()
        let key = Self.key()
        #expect(store.save(image(), key: key))
        let json = try #require(FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "json" })
        let record = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? [String: Any])
        var dict = try #require(record["key"] as? [String: Any])
        #expect(dict.removeValue(forKey: "textBrightness") != nil)
        try JSONSerialization.data(withJSONObject: dict).write(to: json)
        #expect(store.load(key) == nil)
        #expect(store.save(image(), key: key))
        #expect(store.load(key) != nil)
    }

    @MainActor
    @Test func detachDropsTheHostClosures() {
        let model = OpenSnapshotModel(store: makeStore())
        model.leaving = {}
        model.capture = { nil }
        model.detach()
        #expect(model.leaving == nil)
        #expect(model.capture == nil)
    }

    @Test func imageWithoutItsKeyIsNeverShown() throws {
        // The state a reader can see mid-save: the old image is still there and
        // the key is gone (or not yet written).
        let store = makeStore()
        let old = Self.key(progression: 0.2)
        let new = Self.key(progression: 0.8)
        #expect(store.save(image(), key: old))
        let name = try #require(FileManager.default.contentsOfDirectory(atPath: store.directory.path)
            .first { $0.hasSuffix(".json") })
        try FileManager.default.removeItem(at: store.directory.appendingPathComponent(name))
        #expect(store.load(new) == nil)
        #expect(store.load(old) == nil)
    }

    @Test func savingReplacesTheOldPictureForGood() {
        let store = makeStore()
        #expect(store.save(image(), key: Self.key(progression: 0.2)))
        #expect(store.save(image(), key: Self.key(progression: 0.8)))
        #expect(store.load(Self.key(progression: 0.2)) == nil)
        #expect(store.load(Self.key(progression: 0.8)) != nil)
    }
}
