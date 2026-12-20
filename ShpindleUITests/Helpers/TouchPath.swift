// Purpose: Task 0239 — one finger moved along several points with pauses
// (press, drag to a margin, hold, drag back, lift), which XCUICoordinate's
// single press-drag-hold cannot express. Built on XCTest's event synthesis
// classes (`XCPointerEventPath`, `XCSynthesizedEventRecord`), which XCUITest
// itself uses for its gestures; they are not public API, so each step checks
// that the method exists and the helper reports false instead of crashing if a
// later Xcode renames one.
//
// @coordinates-with: ReaderRenderSelectionDragTests.swift

import UIKit
import XCTest

struct TouchPath {
    private enum Step {
        case move(CGPoint, TimeInterval)
        case hold(TimeInterval)
    }

    private let start: CGPoint
    private var steps: [Step] = []

    /// A finger down at `start` (screen points, portrait).
    init(at start: CGPoint) {
        self.start = start
    }

    /// Stays still for `seconds`.
    func hold(_ seconds: TimeInterval) -> TouchPath {
        var copy = self
        copy.steps.append(.hold(seconds))
        return copy
    }

    /// Moves in a straight line to `point` over `seconds`.
    func move(to point: CGPoint, over seconds: TimeInterval) -> TouchPath {
        var copy = self
        copy.steps.append(.move(point, seconds))
        return copy
    }

    /// Plays the path and lifts the finger at its end. Returns once the events
    /// have been delivered, or false when XCTest's synthesis is unavailable.
    @discardableResult
    func perform() -> Bool {
        guard
            let pathClass = NSClassFromString("XCPointerEventPath") as? NSObject.Type,
            let recordClass = NSClassFromString("XCSynthesizedEventRecord") as? NSObject.Type
        else { return false }

        typealias InitPath = @convention(c) (AnyObject, Selector, CGPoint, Double) -> AnyObject
        typealias MovePath = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
        typealias LiftPath = @convention(c) (AnyObject, Selector, Double) -> Void
        typealias InitRecord = @convention(c) (AnyObject, Selector, NSString, Int) -> AnyObject
        typealias AddPath = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        typealias Synthesize = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool

        let initPath = NSSelectorFromString("initForTouchAtPoint:offset:")
        let movePath = NSSelectorFromString("moveToPoint:atOffset:")
        let liftPath = NSSelectorFromString("liftUpAtOffset:")
        let initRecord = NSSelectorFromString("initWithName:interfaceOrientation:")
        let addPath = NSSelectorFromString("addPointerEventPath:")
        let synthesize = NSSelectorFromString("synthesizeWithError:")
        guard
            pathClass.instancesRespond(to: initPath), pathClass.instancesRespond(to: movePath),
            pathClass.instancesRespond(to: liftPath), recordClass.instancesRespond(to: initRecord),
            recordClass.instancesRespond(to: addPath), recordClass.instancesRespond(to: synthesize)
        else { return false }

        func imp<T>(_ cls: NSObject.Type, _ selector: Selector, as type: T.Type) -> T {
            unsafeBitCast(cls.instanceMethod(for: selector), to: type)
        }
        // `alloc` is unavailable to Swift by name.
        func allocate(_ cls: NSObject.Type) -> AnyObject {
            (cls as AnyObject).perform(NSSelectorFromString("alloc")).takeRetainedValue()
        }

        let path = imp(pathClass, initPath, as: InitPath.self)(allocate(pathClass), initPath, start, 0)
        let move = imp(pathClass, movePath, as: MovePath.self)
        var offset: TimeInterval = 0
        var at = start
        for step in steps {
            switch step {
            case let .hold(seconds):
                offset += seconds
                // A move to the same point keeps the touch alive through the hold.
                move(path, movePath, at, offset)
            case let .move(point, seconds):
                // Small steps, so the reader sees a drag and not a jump.
                let count = max(1, Int(seconds / 0.02))
                for index in 1...count {
                    let fraction = CGFloat(index) / CGFloat(count)
                    let next = CGPoint(x: at.x + (point.x - at.x) * fraction, y: at.y + (point.y - at.y) * fraction)
                    move(path, movePath, next, offset + seconds * Double(fraction))
                }
                offset += seconds
                at = point
            }
        }
        imp(pathClass, liftPath, as: LiftPath.self)(path, liftPath, offset + 0.05)

        let record = imp(recordClass, initRecord, as: InitRecord.self)(
            allocate(recordClass), initRecord, "TouchPath" as NSString, UIInterfaceOrientation.portrait.rawValue
        )
        imp(recordClass, addPath, as: AddPath.self)(record, addPath, path)
        var error: NSError?
        let done = imp(recordClass, synthesize, as: Synthesize.self)(record, synthesize, &error)
        if let error { XCTFail("touch path: \(error)") }
        return done
    }
}
