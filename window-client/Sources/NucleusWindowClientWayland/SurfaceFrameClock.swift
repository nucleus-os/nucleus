#if os(Linux)
import Glibc
import NucleusDiagnostics
package import WaylandClientDispatch

/// A surface's presentation clock: its `wl_surface.frame` callbacks.
///
/// The surface is *due* until it presents a frame that carries a frame
/// request, *armed* until the compositor completes that request, and due
/// again once it does. The compositor completes a request when it presents a
/// frame that shows the surface, so a surface it shows nowhere stays armed
/// and renders nothing, while the process keeps serving its connection.
@MainActor
package final class NucleusSurfaceFrameClock {
    private let surface: WaylandProxy<WlSurfaceClient>
    private var callback: WaylandProxy<WlCallbackClient>?
    private var timestamp = NucleusPresentationFrameTimestamp()
    /// When the compositor last presented the surface, in monotonic
    /// nanoseconds.
    package private(set) var lastFrameNanoseconds: UInt64?
    /// The interval between the last two presentations, when they were
    /// consecutive refreshes.
    package private(set) var frameIntervalNanoseconds: UInt64?

    package init(surface: WaylandProxy<WlSurfaceClient>) {
        self.surface = surface
    }

    isolated deinit {}

    package var isDue: Bool { callback == nil }

    /// Queue a frame request on the surface's pending state, for the commit
    /// the next present makes. Does nothing while armed.
    package func arm() {
        guard callback == nil else { return }
        do {
            let callback = try surface.frame()
            try callback.installListener(self)
            self.callback = callback
        } catch {
            NucleusLogger(subsystem: "window-client-frame-clock").error(
                "frame request failed: \(error)")
        }
    }

    /// Ask for the next tick with no new content: a frame request and a
    /// commit that attaches nothing. The compositor completes it with its
    /// next presentation that shows the surface.
    package func requestTick() {
        guard callback == nil else { return }
        arm()
        do {
            try surface.commit()
        } catch {
            disarm()
        }
    }

    /// Forget the outstanding request: its present never reached the
    /// compositor. A later commit may still carry it; its completion then
    /// arrives on a destroyed proxy and is ignored.
    package func disarm() {
        callback = nil
    }

    /// The first presentation the surface can make after `now`: the next
    /// refresh boundary after its last presentation, or `now` before the
    /// clock has measured one.
    package func predictedPresentation(after now: UInt64) -> UInt64 {
        guard let last = lastFrameNanoseconds, let interval = frameIntervalNanoseconds,
            interval > 0
        else { return now }
        guard now > last else { return last &+ interval }
        let elapsed = (now - last) / interval + 1
        return last &+ elapsed &* interval
    }

    private static let longestRefreshNanoseconds: UInt64 = 100_000_000

    private func recordFrame(at nanoseconds: UInt64) {
        if let last = lastFrameNanoseconds, nanoseconds > last,
            nanoseconds - last <= Self.longestRefreshNanoseconds
        {
            frameIntervalNanoseconds = nanoseconds - last
        }
        lastFrameNanoseconds = nanoseconds
    }
}

extension NucleusSurfaceFrameClock: WlCallbackEvents {
    // swift-format-ignore: AlwaysUseLowerCamelCase
    package func done(
        _ proxy: WaylandBorrowedProxy<WlCallbackClient>,
        callback_data callbackData: UInt32
    ) {
        guard let callback, callback.identity == proxy.identity else { return }
        self.callback = nil
        var now = timespec(tv_sec: 0, tv_nsec: 0)
        let observed =
            if unsafe clock_gettime(CLOCK_MONOTONIC, &now) == 0 {
                UInt64(now.tv_sec) * 1_000_000_000 + UInt64(now.tv_nsec)
            } else {
                UInt64(callbackData) * 1_000_000
            }
        recordFrame(
            at: timestamp.resolve(
                protocolMilliseconds: callbackData, observedMonotonicNanoseconds: observed))
    }
}
#endif
