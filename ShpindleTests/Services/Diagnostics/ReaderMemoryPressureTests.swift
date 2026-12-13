// Task 0205: what a memory warning gives back, and the memory marks.

import Foundation
import QuartzCore
import Testing
import UIKit
@testable import ReadiumNavigator
@testable import Shpindle

@MainActor
@Suite("ReaderMemoryPressure — memory warnings and marks", .serialized)
struct ReaderMemoryPressureTests {
    init() {
        EPUBWebViewPool.drain()
        ReaderMemoryPressure.shared.forgetWarning()
    }

    private final class Clock {
        var now: CFTimeInterval = 1000
    }

    @Test func aWarningDrainsThePoolAndRecordsTheFootprint() {
        defer { EPUBWebViewPool.drain() }
        let center = NotificationCenter()
        let pressure = ReaderMemoryPressure()
        pressure.start(center: center)
        defer { pressure.stop(center: center) }
        EPUBWebViewPool.prewarm()
        #expect(EPUBWebViewPool.count == EPUBWebViewPool.capacity)

        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)

        #expect(EPUBWebViewPool.count == 0)
        let mark = ReaderPerformance.recentSamples().last { $0.operation == .memory }
        #expect(mark?.phasesMs["memoryWarning"].map { $0 > 0 } == true)
    }

    @Test func aWarningDropsTheCachedTablesOfContents() async {
        let pressure = ReaderMemoryPressure()
        pressure.handleMemoryWarning()
        // The drop runs on the cache's actor: wait for it, bounded.
        for _ in 0..<100 where await ReaderTOCFactory.cachedContentsCount() > 0 {
            await Task.yield()
        }
        #expect(await ReaderTOCFactory.cachedContentsCount() == 0)
    }

    @Test func noRefillForAMinuteAfterAWarningThenRefillsAgain() {
        let clock = Clock()
        let pressure = ReaderMemoryPressure(now: { clock.now })
        #expect(pressure.allowsPoolRefill)
        pressure.handleMemoryWarning()
        #expect(!pressure.allowsPoolRefill)
        clock.now += ReaderMemoryPressure.refillHoldoff - 1
        #expect(!pressure.allowsPoolRefill)
        clock.now += 1
        #expect(pressure.allowsPoolRefill)
    }

    @Test func theLibraryRefillWaitsOutTheHoldoff() {
        defer {
            EPUBWebViewPool.drain()
            ReaderMemoryPressure.shared.forgetWarning()
        }
        ReaderMemoryPressure.shared.handleMemoryWarning()
        ReaderWebViewPrewarm.refill(formats: ["epub"], isLibraryShowing: true, isAppInBackground: false)
        #expect(EPUBWebViewPool.count == 0)
        ReaderMemoryPressure.shared.forgetWarning()
        ReaderWebViewPrewarm.refill(formats: ["epub"], isLibraryShowing: true, isAppInBackground: false)
        #expect(EPUBWebViewPool.count == EPUBWebViewPool.capacity)
    }

    @Test func theFootprintIsReadable() throws {
        let bytes = try #require(MemoryFootprint.currentBytes())
        #expect(bytes > 1_000_000)
    }

    @Test func fiftyTurnsRecordOneMark() {
        ReaderMemoryMarks.resetTurns()
        for _ in 0..<(ReaderMemoryMarks.turnsPerMark - 1) {
            ReaderPerformance(.tapForward, includesBook: false).finish()
        }
        #expect(ReaderPerformance.recentSamples().last?.operation == .tapForward)
        ReaderPerformance(.swipeBackward, includesBook: false).finish()
        #expect(ReaderPerformance.recentSamples().last?.phasesMs["turns50"] != nil)
    }

    @Test func liveReaderObjectsCountOnlyWhatIsStillHeld() {
        var held: NSObject? = NSObject()
        let kept = NSObject()
        LiveReaderObjects.track(held!, as: "testObject")
        LiveReaderObjects.track(kept, as: "testObject")
        LiveReaderObjects.track(kept, as: "testObject")
        #expect(LiveReaderObjects.counts()["testObject"] == 2)
        held = nil
        #expect(LiveReaderObjects.counts()["testObject"] == 1)
        _ = held
        withExtendedLifetime(kept) {}
    }

    // MARK: Task 0209: the after-close mark

    private func marksCount(_ point: String) -> Int {
        ReaderPerformance.recentSamples().filter { $0.operation == .memory && $0.phasesMs[point] != nil }.count
    }

    @Test func theClosedMarkWaitsForTheReaderToLetGo() async {
        let sleeper = ManualSleeper()
        let before = marksCount("readerClosed")
        let settle = Task { await ReaderMemoryMarks.readerClosedSettled(sleep: sleeper.sleep, isLibraryShowing: { true }) }
        await sleeper.waitUntilSleeping()
        #expect(await sleeper.requested == [ReaderMemoryMarks.closedSettleDelay])
        #expect(marksCount("readerClosed") == before)
        await sleeper.fireAll()
        #expect(await settle.value)
        #expect(marksCount("readerClosed") == before + 1)
    }

    @Test func aReaderOpenedDuringTheWaitIsNotMeasuredAsClosed() async {
        let sleeper = ManualSleeper()
        var showing = true
        let before = marksCount("readerClosed")
        let settle = Task { await ReaderMemoryMarks.readerClosedSettled(sleep: sleeper.sleep, isLibraryShowing: { showing }) }
        await sleeper.waitUntilSleeping()
        showing = false
        await sleeper.fireAll()
        #expect(await settle.value == false)
        #expect(marksCount("readerClosed") == before)
    }

    @Test func aCancelledWaitRecordsNothing() async {
        let sleeper = ManualSleeper()
        let before = marksCount("readerClosed")
        let settle = Task { await ReaderMemoryMarks.readerClosedSettled(sleep: sleeper.sleep, isLibraryShowing: { true }) }
        await sleeper.waitUntilSleeping()
        settle.cancel()
        #expect(await settle.value == false)
        #expect(marksCount("readerClosed") == before)
    }
}
