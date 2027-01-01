import BitmeadowAnimation
import BitmeadowGeometry
import BitmeadowSynchronization
import BitmeadowWindowClientWayland
import Testing
import WaylandClientDispatch

/// The hand-over of a gesture from the UI to a scroll session: every message
/// moves the content once, whoever it reaches.
@Suite struct ScrollGestureRouteTests {
    /// A route and what a UI that lags behind it got.
    private final class Harness {
        let route = ScrollGestureRoute(now: { 1_000_000_000 })
        private var waiting: [(serial: UInt64, events: [WaylandInputEvent])] = []
        /// The distance the UI scrolled by itself, and the ends it heard.
        var scrolled = 0.0
        var ends = 0

        func send(_ events: [WaylandInputEvent]) {
            if let serial = route.admit(events) { waiting.append((serial, events)) }
        }

        func scroll(_ distance: Double, at time: UInt32) {
            send([
                .axisSource(1), .axis(time: time, vertical: true, value: distance), .pointerFrame,
            ])
        }

        func stop(at time: UInt32) { send([.axisSource(1), .axisStop(time: time), .pointerFrame]) }

        /// The UI handles its next `count` messages.
        func handle(_ count: Int = .max) {
            for _ in 0..<min(count, waiting.count) {
                let (serial, events) = waiting.removeFirst()
                let delivery = route.deliver(serial)
                guard delivery != .none else { continue }
                for event in events {
                    switch event {
                    case .axis(_, _, let value) where delivery == .all: scrolled += value
                    case .axisStop, .touchUp, .touchCancel: ends += 1
                    default: break
                    }
                }
            }
        }

        var waitingCount: Int { waiting.count }
    }

    /// A scroll that only adds up what it is told.
    private final class Scroll: ScrollInput {
        struct Record {
            var offset: Double
            var isHeld = true
            var isCancelled = false
        }
        private let record: Lock<Record>
        init(at offset: Double) { record = Lock(Record(offset: offset)) }

        var offset: Double { record.withLock { $0.offset } }
        var isHeld: Bool { record.withLock { $0.isHeld } }
        var isCancelled: Bool { record.withLock { $0.isCancelled } }

        func drag(x: Double, y: Double, at time: UInt64) { record.withLock { $0.offset += y } }
        func lift(at time: UInt64, isCancelled: Bool) {
            record.withLock {
                $0.isHeld = false
                $0.isCancelled = isCancelled
            }
        }
        func grab(x: Double, y: Double, at time: UInt64) -> Bool {
            record.withLock { $0.isHeld = true }
            return true
        }
        func rest(at time: UInt64) {}
    }

    private func session(at offset: Double = 0) -> Scroll { Scroll(at: offset) }

    @Test func eachMovementCountsOnceWhereverTheUIIs() {
        // The UI may be any number of messages behind when it lets go.
        for handled in 1...8 {
            let harness = Harness()
            for step in 1...8 as ClosedRange<UInt32> { harness.scroll(1, at: 900 + step) }
            harness.handle(handled)
            let session = session(at: harness.scrolled)
            #expect(harness.route.handOver(.trackpad, to: session))
            for step in 9...12 as ClosedRange<UInt32> { harness.scroll(1, at: 900 + step) }
            harness.handle()
            #expect(harness.scrolled == Double(handled))
            #expect(session.offset == 12)
            #expect(harness.waitingCount == 0)
        }
    }

    @Test func theUIHearsOfTheEndAndTheNextGestureIsItsOwn() {
        let harness = Harness()
        harness.scroll(1, at: 900)
        harness.handle()
        let session = session(at: 1)
        #expect(harness.route.handOver(.trackpad, to: session))
        harness.scroll(1, at: 910)
        // The last movement can come with the stop.
        harness.send([
            .axisSource(1), .axis(time: 920, vertical: true, value: 3), .axisStop(time: 920),
            .pointerFrame,
        ])
        harness.handle()
        #expect(harness.ends == 1)
        #expect(harness.scrolled == 1)
        #expect(!session.isHeld)
        harness.route.takeBack(session)
        harness.scroll(5, at: 930)
        harness.handle()
        #expect(harness.scrolled == 6)
    }

    @Test func aGestureOverBeforeTheHandOverStaysWithTheUI() {
        let harness = Harness()
        harness.send([
            .axisSource(1), .axis(time: 900, vertical: true, value: 3), .axisStop(time: 900),
            .pointerFrame,
        ])
        harness.handle()
        #expect(!harness.route.handOver(.trackpad, to: session()))
        // One the UI has not heard the end of yet ends in the session.
        harness.scroll(1, at: 910)
        harness.handle()
        harness.stop(at: 920)
        let session = session()
        #expect(harness.route.handOver(.trackpad, to: session))
        #expect(!session.isHeld)
        harness.handle()
        #expect(harness.ends == 2)
    }

    @Test func aSecondFlickGoesOnUnlessThePointerMoved() {
        for moves in [false, true] {
            let harness = Harness()
            harness.scroll(20, at: 900)
            harness.handle()
            let session = session(at: 20)
            #expect(harness.route.handOver(.trackpad, to: session))
            for step in 1...5 as ClosedRange<UInt32> { harness.scroll(20, at: 900 + step * 8) }
            harness.stop(at: 944)
            if moves { harness.send([.pointerChanged, .pointerFrame]) }
            harness.scroll(20, at: 960)
            #expect(session.isHeld == !moves)
            harness.handle()
            #expect(harness.scrolled == (moves ? 40 : 20))
        }
    }

    @Test func leavingTheSurfaceEndsTheSession() {
        let harness = Harness()
        harness.scroll(20, at: 900)
        harness.handle()
        let session = session(at: 20)
        #expect(harness.route.handOver(.trackpad, to: session))
        for step in 1...5 as ClosedRange<UInt32> { harness.scroll(20, at: 900 + step * 8) }
        harness.send([.pointerLeft, .pointerFrame])
        // The screen locked: nothing glides, and later input is another's.
        #expect(!session.isHeld)
        #expect(session.isCancelled)
        harness.scroll(20, at: 960)
        harness.handle()
        #expect(session.offset == 120)
        #expect(harness.scrolled == 40)
    }

    @Test func aWheelBesideTheGestureIsTheUIs() {
        let harness = Harness()
        harness.scroll(1, at: 900)
        harness.handle()
        let session = session(at: 1)
        #expect(harness.route.handOver(.trackpad, to: session))
        harness.send([.axisSource(0), .axis(time: 905, vertical: true, value: 10), .pointerFrame])
        harness.scroll(1, at: 910)
        harness.handle()
        #expect(harness.scrolled == 11)
        #expect(session.offset == 2)
    }

    @Test func aTouchMovesTheContentThroughTheViewsTransform() {
        let harness = Harness()
        harness.send([.touchDown(id: 3, x: 100, y: 100)])
        harness.send([.touchMotion(time: 900, id: 3, x: 100, y: 80)])
        harness.handle()
        let session = session(at: 500)
        // The view is drawn at twice its size.
        let touch = ScrollGestureRoute.Gesture.touch(
            id: 3, right: Point(x: 0.5, y: 0), down: Point(x: 0, y: 0.5))
        #expect(harness.route.handOver(touch, to: session))
        harness.send([.touchMotion(time: 910, id: 3, x: 100, y: 60)])
        harness.send([.touchMotion(time: 910, id: 4, x: 0, y: 0)])
        #expect(session.offset == 510)
        harness.send([.touchUp(time: 920, id: 3)])
        harness.handle()
        #expect(harness.ends == 1)
        #expect(!session.isHeld)
    }

    @Test func aSecondFingerGivesTheGestureBack() {
        let harness = Harness()
        harness.send([.touchDown(id: 3, x: 100, y: 100)])
        harness.handle()
        let session = session(at: 500)
        let touch = ScrollGestureRoute.Gesture.touch(
            id: 3, right: Point(x: 1, y: 0), down: Point(x: 0, y: 1))
        #expect(harness.route.handOver(touch, to: session))
        harness.send([.touchMotion(time: 910, id: 3, x: 100, y: 60)])
        #expect(harness.waitingCount == 0)
        harness.send([.touchDown(id: 4, x: 10, y: 10)])
        harness.send([.touchMotion(time: 920, id: 3, x: 100, y: 50)])
        #expect(harness.waitingCount == 2)
        #expect(session.isHeld)
        #expect(session.offset == 540)
    }
}
