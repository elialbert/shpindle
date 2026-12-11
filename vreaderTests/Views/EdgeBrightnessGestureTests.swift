import Testing
import CoreGraphics
@testable import vreader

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
        #expect(abs(EdgeBrightnessGesture.brightness(start: 0.5, deltaY: -200, height: 800) - 0.75) < 0.001)
        #expect(EdgeBrightnessGesture.brightness(start: 0.5, deltaY: -5000, height: 800) == 1)
        #expect(EdgeBrightnessGesture.brightness(start: 0.5, deltaY: 5000, height: 800) == 0)
        #expect(EdgeBrightnessGesture.brightness(start: 0.5, deltaY: 100, height: 0) == 0.5)
        #expect(EdgeBrightnessGesture.brightness(start: 0.5, deltaY: .nan, height: 800) == 0.5)
    }

    @Test func restoreReturnsOriginalWhenUnchangedSinceGesture() {
        var r = EdgeBrightnessRestore()
        r.begin(current: 0.4)
        r.didApply(0.8)
        r.begin(current: 0.8) // a second activation keeps the first original
        #expect(r.restoreTarget(current: 0.8) == 0.4)
        #expect(r.restoreTarget(current: 0.8) == nil) // already restored
    }

    @Test func restoreKeepsLaterExternalChange() {
        var r = EdgeBrightnessRestore()
        r.begin(current: 0.4)
        r.didApply(0.8)
        #expect(r.restoreTarget(current: 0.2) == nil)
    }

    @Test func nothingToRestoreWithoutGesture() {
        var r = EdgeBrightnessRestore()
        #expect(r.restoreTarget(current: 0.5) == nil)
    }

    @Test func externalChangeBetweenActivationsBecomesNewOriginal() {
        var r = EdgeBrightnessRestore()
        r.begin(current: 0.4)
        r.didApply(0.8)
        r.begin(current: 0.2) // user changed it elsewhere meanwhile
        r.didApply(0.6)
        #expect(r.restoreTarget(current: 0.6) == 0.2)
    }
}
