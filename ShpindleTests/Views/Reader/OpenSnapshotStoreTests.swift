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
        ("size class", Self.key(sizeClass: 2)),
    ])
    func missWhenAnythingDiffers(_ changed: (String, OpenSnapshotKey)) {
        let store = makeStore()
        store.save(image(), key: Self.key())
        #expect(store.load(changed.1) == nil, "\(changed.0) must invalidate")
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

    @Test func textBrightnessInvalidates() {
        func k(_ offset: Double) -> OpenSnapshotKey {
            OpenSnapshotKey(
                book: "b", href: "h", progression: 0.1, theme: "dark", fontFamily: "f",
                fontSize: 17, lineSpacing: 1.5, cjkSpacing: false,
                size: CGSize(width: 10, height: 10), scale: 3, sizeClass: 1, textBrightnessOffset: offset)
        }
        let store = makeStore()
        #expect(store.save(image(), key: k(0)))
        #expect(store.load(k(0.2)) == nil)
        #expect(store.load(k(0)) != nil)
        #expect(k(0.2) == k(0.2001))
    }

    /// Task 0152: a picture taken at another screen brightness (Dark theme) is
    /// never shown, so the open never flashes an undimmed page.
    @Test func lowLightInvalidates() {
        func k(_ factor: Double) -> OpenSnapshotKey {
            OpenSnapshotKey(
                book: "b", href: "h", progression: 0.1, theme: "dark", fontFamily: "f",
                fontSize: 17, lineSpacing: 1.5, cjkSpacing: false,
                size: CGSize(width: 10, height: 10), scale: 3, sizeClass: 1, lowLightFactor: factor)
        }
        let store = makeStore()
        #expect(store.save(image(), key: k(1)))
        #expect(store.load(k(LowLight.factor(screenBrightness: 0))) == nil)
        #expect(store.load(k(1)) != nil)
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
        var dict = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? [String: Any])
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
