// Idle protocols on the router, owned by one IdleManager:
//   - zwp_idle_inhibit_manager_v1: a client creates an inhibitor bound to a
//     surface to keep the session awake while that surface is shown. Regular
//     idle notifications wait while any inhibitor's window shows.
//   - ext_idle_notifier_v1: a client asks to be told when the seat has been idle
//     for a timeout. The router owns the notification registry and the idled/
//     resumed event delivery; the reactor's monotonic timer drives it (idleTick /
//     noteUserInput), computing deadlines from nextDeadlineMs.
//
// The clock is parameterized (timestamps passed
// in) so the mechanism is reactor-independent and directly testable. Regular
// notifications are suppressed while inhibited; input-only
// notifications (get_input_idle_notification, v2) ignore inhibitors.

import WaylandServer
import WaylandServerDispatch

@MainActor
@safe final class IdleManager {
    private var inhibitors = WeakObjectList<IdleInhibitor>()
    /// Last user-input time (ms, monotonic). Notification deadlines are relative.
    private var lastInputMs: UInt64 = 0
    private var notifications = WeakObjectList<ExtIdleNotification>()
    /// Whether an application asked outside Wayland for the display to stay
    /// on, which counts as an inhibitor whose window shows.
    var isHeldByRequest = false
    /// Whether an inhibitor held regular notifications back at the last tick.
    private var wasInhibited = false
    /// When one last did. Whoever watched a film gets the whole timeout after it.
    private var lastInhibitedMs: UInt64 = 0

    // MARK: compositor / reactor seam

    /// Earliest deadline (ms) across notifications that can still fire, or nil if
    /// none are armed. Regular notifications are excluded while inhibited.
    var nextDeadlineMs: UInt64? {
        armed().map(deadlineMs(of:)).min()
    }

    private func deadlineMs(of notification: ExtIdleNotification) -> UInt64 {
        let since = notification.inputOnly ? lastInputMs : max(lastInputMs, lastInhibitedMs)
        return since + UInt64(notification.timeoutMs)
    }

    /// The notifications that may still fire. Asked every turn of the loop, so
    /// what shows is looked up only when it decides something.
    private func armed() -> [ExtIdleNotification] {
        let waiting = notifications.liveValues().filter { !$0.idled }
        guard waiting.contains(where: { !$0.inputOnly }),
            isHeldByRequest || inhibitors.liveValues().contains(where: \.isShown)
        else { return waiting }
        return waiting.filter(\.inputOnly)
    }

    /// Record user input at `atMs`: resume any idled notifications and reset the
    /// idle clock.
    func noteUserInput(atMs: UInt64) {
        lastInputMs = atMs
        for notification in notifications.liveValues()
        where notification.idled {
            notification.sendResumed()
        }
    }

    /// Advance the idle clock to `nowMs`: fire `idled` for notifications whose
    /// deadline has elapsed and that are not suppressed by an inhibitor.
    func idleTick(nowMs: UInt64) {
        let armed = armed()
        let isInhibited = notifications.liveValues().contains { waiting in
            !waiting.idled && !waiting.inputOnly && !armed.contains { $0 === waiting }
        }
        if isInhibited || wasInhibited { lastInhibitedMs = nowMs }
        wasInhibited = isInhibited
        for n in armed where nowMs >= deadlineMs(of: n) { n.sendIdled() }
    }

    // MARK: inhibitor bookkeeping

    fileprivate func addInhibitor(_ inhibitor: IdleInhibitor) {
        inhibitors.append(inhibitor)
    }
    fileprivate func removeInhibitor(_ inhibitor: IdleInhibitor) {
        inhibitors.remove(inhibitor)
    }
    fileprivate func addNotification(_ n: ExtIdleNotification) {
        notifications.append(n)
    }
    fileprivate func removeNotification(_ n: ExtIdleNotification) {
        notifications.remove(n)
    }

    // The inhibitor and notification children use generated destroy-only dispatch.
    fileprivate func makeNotification(
        id: WlNewId<ExtIdleNotificationV1Server>,
        timeout: UInt32,
        inputOnly: Bool
    ) {
        _ = id.create(
            owner: { handle in
                ExtIdleNotification(
                    resource: handle,
                    manager: self,
                    timeoutMs: timeout,
                    inputOnly: inputOnly)
            },
            installed: { notification in
                self.addNotification(notification)
            })
    }
}

extension IdleManager: ZwpIdleInhibitManagerV1Requests {
    // Both the inhibit-manager and notifier protocols default `destroy`; conforming to both makes the
    // default ambiguous, so pin it explicitly (plain teardown — the manager outlives its resources).
    func destroy(_ request: WaylandRequest<ZwpIdleInhibitManagerV1Server>) {
        request.destroy()
    }

    // create_inhibitor(id, surface)
    func createInhibitor(
        _ request: WaylandRequest<ZwpIdleInhibitManagerV1Server>,
        id: WlNewId<ZwpIdleInhibitorV1Server>,
        surface surfaceRes: WaylandBorrowedObject<WlSurfaceServer>
    ) {
        let surface = surfaceRes.owner(as: WlSurface.self)
        _ = id.create(
            owner: { handle in
                IdleInhibitor(
                    resource: handle, manager: self, surface: surface)
            },
            installed: { inhibitor in
                self.addInhibitor(inhibitor)
            })
    }
}

extension IdleManager: ExtIdleNotifierV1Requests {
    func getIdleNotification(
        _ request: WaylandRequest<ExtIdleNotifierV1Server>,
        id: WlNewId<ExtIdleNotificationV1Server>,
        timeout: UInt32, seat: WaylandBorrowedObject<WlSeatServer>
    ) {
        makeNotification(id: id, timeout: timeout, inputOnly: false)
    }
    func getInputIdleNotification(
        _ request: WaylandRequest<ExtIdleNotifierV1Server>,
        id: WlNewId<ExtIdleNotificationV1Server>,
        timeout: UInt32, seat: WaylandBorrowedObject<WlSeatServer>
    ) {
        makeNotification(id: id, timeout: timeout, inputOnly: true)
    }
}

/// zwp_idle_inhibitor_v1 owner (Rule 9). It inhibits while an output shows its
/// surface's window: not while that is minimized, on a hidden workspace,
/// behind a fullscreen window or behind the lock.
@MainActor
final class IdleInhibitor {
    private let resource: WaylandResourceHandle<ZwpIdleInhibitorV1Server>
    private weak var manager: IdleManager?
    private weak var surface: WlSurface?

    init(
        resource: WaylandResourceHandle<ZwpIdleInhibitorV1Server>,
        manager: IdleManager,
        surface: WlSurface?
    ) {
        self.resource = resource
        self.manager = manager
        self.surface = surface
    }

    var isShown: Bool {
        guard let surface, let compositor = surface.compositor else { return false }
        return !compositor.displaysShowing(surface).isEmpty
    }

    isolated deinit { manager?.removeInhibitor(self) }
}

/// ext_idle_notification_v1 owner (Rule 9). Sends idled/resumed (each guarded so
/// the protocol's "no two idled without a resumed" invariant holds).
@MainActor
@safe final class ExtIdleNotification {
    private weak var manager: IdleManager?
    let timeoutMs: UInt32
    let inputOnly: Bool
    private(set) var idled = false
    private let resource: WaylandResourceHandle<ExtIdleNotificationV1Server>

    init(
        resource: WaylandResourceHandle<ExtIdleNotificationV1Server>,
        manager: IdleManager,
        timeoutMs: UInt32,
        inputOnly: Bool
    ) {
        self.resource = resource
        self.manager = manager
        self.timeoutMs = timeoutMs
        self.inputOnly = inputOnly
    }
    func sendIdled() {
        guard !idled else { return }
        idled = true
        resource.sendIdled()
    }
    func sendResumed() {
        guard idled else { return }
        idled = false
        resource.sendResumed()
    }

    isolated deinit { manager?.removeNotification(self) }
}
