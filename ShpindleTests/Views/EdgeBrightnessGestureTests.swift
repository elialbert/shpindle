import Testing
import CoreGraphics
@testable import Shpindle

struct EdgeBrightnessGestureTests {
    @Test func zoneIsWiderOf44Or12Percent() {
        #expect(EdgeBrightnessGesture.zoneWidth(containerWidth: 300) == 44)
        #expect(abs(EdgeBrightnessGesture.zoneWidth(containerWidth: 500) - 60) < 0.001)
    }

    @Test func zoneRespectsSafeArea() {
        #expect(EdgeBrightnessGesture.zoneContains(x: 390, containerWidth: 400, safeRight: 0))
        #expect(!EdgeBrightnessGesture.zoneContains(x: 390, containerWidth: 400, safeRight: 20))
        #expect(!EdgeBrightnessGesture.zoneContains(x: 300, containerWidth: 400, safeRight: 0))
    }

    @Test func noActivationBeforeHoldOrAfterMovement() {
        #expect(!EdgeBrightnessGesture.shouldActivate(heldFor: 0.3, movement: 0))
        #expect(!EdgeBrightnessGesture.shouldActivate(heldFor: 1.0, movement: 25))
        #expect(EdgeBrightnessGesture.shouldActivate(heldFor: EdgeBrightnessGesture.holdDuration, movement: 4))
    }

    @Test func dragMapsUpToBrighterAndClamps() {
        #expect(abs(EdgeBrightnessGesture.brightness(start: 0.5, deltaY: -80, height: 800) - 0.75) < 0.001)
        #expect(EdgeBrightnessGesture.brightness(start: 0.5, deltaY: -5000, height: 800) == 1)
        #expect(EdgeBrightnessGesture.brightness(start: 0.5, deltaY: 5000, height: 800) == 0)
        #expect(EdgeBrightnessGesture.brightness(start: 0.5, deltaY: 100, height: 0) == 0.5)
        #expect(EdgeBrightnessGesture.brightness(start: 0.5, deltaY: .nan, height: 800) == 0.5)
    }

    @Test func fullRangeFitsInFractionOfHeight() {
        let h: CGFloat = 800
        let travel = h * EdgeBrightnessGesture.fullRangeTravelFraction
        #expect(EdgeBrightnessGesture.fullRangeTravelFraction >= 1.0 / 3.0 && EdgeBrightnessGesture.fullRangeTravelFraction <= 0.5)
        #expect(EdgeBrightnessGesture.brightness(start: 0, deltaY: -travel, height: h) == 1)
        #expect(EdgeBrightnessGesture.brightness(start: 1, deltaY: travel, height: h) == 0)
    }

    @Test func reversalAfterClampRespondsAtOnce() {
        let h: CGFloat = 800
        var start = 0.5, startY: CGFloat = 400
        // Overshoot upward to y=0 (clamped at 1), then reverse by 20pt.
        var y: CGFloat = 0
        var level = EdgeBrightnessGesture.brightness(start: start, deltaY: y - startY, height: h)
        #expect(level == 1)
        (start, startY) = EdgeBrightnessGesture.rebased(level: level, start: start, startY: startY, currentY: y)
        y = 20
        level = EdgeBrightnessGesture.brightness(start: start, deltaY: y - startY, height: h)
        #expect(level < 1)
        #expect(abs(level - (1 - 20.0 / 320.0)) < 0.001)
    }
}
