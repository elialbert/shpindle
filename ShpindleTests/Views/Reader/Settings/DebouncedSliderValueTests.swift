// Purpose: The font-size slider applies only the value a drag settles on.

import Testing
import Foundation
@testable import Shpindle

@MainActor
@Suite("DebouncedSliderValue")
struct DebouncedSliderValueTests {

    @Test(.timeLimit(.minutes(1))) func appliesOnlyTheLastTickAfterTheQuietPeriod() async {
        let slider = DebouncedSliderValue(wait: { await Task.yield() })
        var applied: [CGFloat] = []

        slider.set(16) { applied.append($0) }
        slider.set(18) { applied.append($0) }
        let last = slider.set(22) { applied.append($0) }
        #expect(applied.isEmpty)
        #expect(slider.draft == 22)

        await last.value

        #expect(applied == [22])
        #expect(slider.draft == nil)
    }

    @Test func flushAppliesAPendingValueOnce() async {
        let slider = DebouncedSliderValue(wait: { try await Task.sleep(for: .seconds(3600)) })
        var applied: [CGFloat] = []
        let timer = slider.set(20) { applied.append($0) }

        #expect(slider.flush())
        #expect(!slider.flush())
        await timer.value

        #expect(applied == [20])
    }

    @Test func discardDropsThePendingValue() async {
        let slider = DebouncedSliderValue(wait: { try await Task.sleep(for: .seconds(3600)) })
        var applied: [CGFloat] = []
        let timer = slider.set(20) { applied.append($0) }

        slider.discard()
        await timer.value

        #expect(slider.draft == nil)
        #expect(!slider.flush())
        #expect(applied.isEmpty)
    }
}
