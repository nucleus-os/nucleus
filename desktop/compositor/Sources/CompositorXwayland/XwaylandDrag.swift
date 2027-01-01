// Drag and drop between X clients and Wayland clients, by XDND.
//
// In XDND the client a drag begins in keeps the pointer, finds the window under
// it, and sends that window messages: it entered, it is here, it left, it was
// dropped. The window answers whether it takes the drop. What is dragged is the
// `XdndSelection` selection, which the target converts.
//
// - A Wayland client's drag over an X window: this is the source of XDND's
//   messages and owns the selection for as long as the drag lasts.
// - An X client's drag over what no X window shows: the X client would find
//   nothing there, or an X window that is covered. So a window of this type
//   that shows nothing covers the X screen meanwhile. The X client's messages
//   to it move a drag of the seat's, which Wayland clients see.
// - An X client's drag over an X window needs nothing of the desktop.

package import CompositorServerTypes
@unsafe import CompositorXcbC
@unsafe import Glibc

/// Where a drag is in the messages of XDND.
enum XdndMessage {
    static let version: UInt32 = 5

    /// A point of the X screen in one word.
    static func word(x: Int, y: Int) -> UInt32 {
        UInt32(UInt16(bitPattern: Int16(clamping: x))) << 16
            | UInt32(UInt16(bitPattern: Int16(clamping: y)))
    }

    static func point(_ word: UInt32) -> (x: Int, y: Int) {
        (
            Int(Int16(bitPattern: UInt16(truncatingIfNeeded: word >> 16))),
            Int(Int16(bitPattern: UInt16(truncatingIfNeeded: word)))
        )
    }

    static func action(_ atom: xcb_atom_t, _ atoms: AtomTable) -> DragActions {
        switch atom {
        case 0: []
        case atoms[.XdndActionMove]: .move
        case atoms[.XdndActionAsk]: .ask
        // A target may name an action of its own, which copies.
        default: .copy
        }
    }

    /// The action a target is asked for out of all a source allows: the one
    /// that loses nothing, if it can be.
    static func proposal(_ actions: DragActions, _ atoms: AtomTable) -> xcb_atom_t {
        if actions.contains(.copy) { return atoms[.XdndActionCopy] }
        if actions.contains(.move) { return atoms[.XdndActionMove] }
        if actions.contains(.ask) { return atoms[.XdndActionAsk] }
        return 0
    }

    static func atom(_ action: DragActions, _ atoms: AtomTable) -> xcb_atom_t {
        action.isEmpty ? 0 : proposal(action, atoms)
    }
}

@MainActor
@safe package final class XwaylandDrag {
    /// What an X client drags, as Wayland clients see it.
    fileprivate final class Source: DragSource {
        /// The X client's window that XDND's answers go to.
        let window: xcb_window_t
        let selectionMimeTypes: [String]
        let targets: [String: xcb_atom_t]
        var dragActions: DragActions = .copy
        var selected: DragActions = []
        /// The time of the client's last message, by which some clients know
        /// that a request is for what they drag.
        var time: xcb_timestamp_t = 0
        var isDropped = false
        /// A Wayland client was given the drop.
        var delivered = false
        /// The X client was told how its drop ended.
        var finished = false
        private weak var drag: XwaylandDrag?

        init(window: xcb_window_t, content: XwaylandOfferedContent, drag: XwaylandDrag) {
            self.window = window
            selectionMimeTypes = content.mimeTypes
            targets = content.targets
            self.drag = drag
        }

        func sendSelection(mime: String, fd: Int32) {
            guard let drag, let target = targets[mime] else {
                close(fd)
                return
            }
            drag.transfers.convert(
                drag.atoms[.XdndSelection], to: target, time: time, into: fd)
        }

        func selectionCancelled() {}
        func dragAccepted(_ mimeType: String?) { drag?.answer(self) }
        func dragSelected(_ action: DragActions) {
            selected = action
            drag?.answer(self)
        }
        func dragDropped() { delivered = true }
        func dragFinished() { drag?.finish(self, taken: true) }
        func dragCancelled() { drag?.finish(self, taken: false) }
    }

    /// A drag an X client began.
    private final class XDrag {
        /// What it drags, while it is over the cover.
        var source: Source?
        var coverShows = false
        /// When the user let go. The X client has yet to say what of.
        var releasedNs: UInt64?
    }

    /// The X window a Wayland client's drag is over.
    private final class Target {
        let surface: XwaylandSurface
        /// The version both speak, once the window said that it takes drops.
        var version: UInt32?
        var place: (word: UInt32, timeMsec: UInt32)?
        /// The window has the last place it was sent still to answer.
        var awaitsAnswer = false
        var accepted: DragActions?
        /// When the user let go over it.
        var releasedNs: UInt64?
        /// It was sent the drop.
        var dropped = false

        init(_ surface: XwaylandSurface) { self.surface = surface }
    }

    private let io: XIO
    private let atoms: AtomTable
    fileprivate let transfers: XwaylandSelectionTransfers
    private let exchange: any DragExchange
    private let driver: any XwaylandWindowDriver
    /// The X window the desktop knows by an id.
    private let surface: @MainActor (UInt64) -> XwaylandSurface?

    /// The window a Wayland client's drag comes from.
    private let window: xcb_window_t
    /// The window an X client's drag finds where no X window shows. It waits
    /// beside the screen.
    private let cover: xcb_window_t
    /// As large as an X screen can be.
    nonisolated private static let side: UInt16 = 32767
    nonisolated private static let aside: Int32 = -32767

    private var xDrag: XDrag?
    private weak var offered: (any DragSource)?
    private var target: Target?
    private var ownsSelection = false
    private var ownershipTime: xcb_timestamp_t = 0

    init(
        io: XIO, window: UInt32, cover: UInt32, atoms: AtomTable, rootWindow: xcb_window_t,
        transfers: XwaylandSelectionTransfers, exchange: any DragExchange,
        driver: any XwaylandWindowDriver,
        surface: @escaping @MainActor (UInt64) -> XwaylandSurface?
    ) {
        self.io = io
        self.window = window
        self.cover = cover
        self.atoms = atoms
        self.transfers = transfers
        self.exchange = exchange
        self.driver = driver
        self.surface = surface
        transfers.createWindow(window)
        unsafe io.write { conn in
            // As large as an X screen can be. Its client places it, so it is
            // no window of the desktop's.
            var values: [UInt32] = [1]
            _ = unsafe xcb_create_window(
                conn, 0, cover, rootWindow, Int16(Self.aside), 0, Self.side, Self.side, 0,
                UInt16(XCB_WINDOW_CLASS_INPUT_ONLY.rawValue), 0,
                XCB_CW_OVERRIDE_REDIRECT.rawValue, &values)
            // Chrome finds only windows that have a name.
            let name = "Bitmeadow"
            _ = unsafe xcb_change_property(
                conn, UInt8(XCB_PROP_MODE_REPLACE.rawValue), cover,
                xcb_atom_t(XCB_ATOM_WM_NAME.rawValue), xcb_atom_t(XCB_ATOM_STRING.rawValue), 8,
                UInt32(name.utf8.count), name)
            _ = unsafe xcb_map_window(conn, cover)
            unsafe hearOwner(of: atoms[.XdndSelection], window: window, conn)
        }
        transfers.write(
            [XdndMessage.version], type: atoms[.ATOM], to: atoms[.XdndAware], of: cover)
        exchange.xDropTarget = self
    }

    /// The X server is going away, and every drag with it.
    func shutDown() {
        endXDrag()
        abandonTarget()
        exchange.xDropTarget = nil
    }

    func owns(_ window: xcb_window_t) -> Bool { window == self.window || window == cover }

    /// When a drop that nobody has answered is given up.
    var nextDeadlineNs: UInt64? {
        guard !transfers.carries(atoms[.XdndSelection]) else { return nil }
        return [xDrag?.releasedNs, target?.releasedNs].compactMap { $0 }.min().map {
            $0 + XwaylandSelectionTransfers.stallLimitNs
        }
    }

    func expire(nowNs: UInt64) {
        guard let nextDeadlineNs, nowNs >= nextDeadlineNs else { return }
        if xDrag?.releasedNs != nil { endXDrag() }
        if target?.releasedNs != nil { abandonTarget() }
    }

    private func send(
        _ type: AtomId, to window: xcb_window_t, from sender: xcb_window_t,
        _ d1: UInt32 = 0, _ d2: UInt32 = 0, _ d3: UInt32 = 0, _ d4: UInt32 = 0
    ) {
        unsafe io.write { [atoms] conn in
            var event = xcb_client_message_event_t()
            event.response_type = UInt8(XCB_CLIENT_MESSAGE)
            event.format = 32
            event.window = window
            event.type = atoms[type]
            unsafe event.data.data32 = (sender, d1, d2, d3, d4)
            withUnsafeBytes(of: &event) { raw in
                _ = unsafe xcb_send_event(
                    conn, 0, window, 0, raw.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
        }
    }

    /// A message to one of this type's windows. Returns whether it was.
    func clientMessage(_ event: xcb_client_message_event_t) -> Bool {
        guard owns(event.window), event.format == 32 else { return false }
        let data = unsafe event.data.data32
        switch atoms.id(of: event.type) {
        case .XdndEnter: entered(data)
        case .XdndPosition: moved(data)
        case .XdndLeave: left(data.0)
        case .XdndDrop: dropped(data)
        case .XdndStatus: answered(data)
        case .XdndFinished: finished(data)
        default: break
        }
        return true
    }

    // ── an X client's drag, over Wayland clients ──────────────────────────────

    /// The drag selection's owner changed.
    func ownerChanged(_ event: xcb_xfixes_selection_notify_event_t) {
        if event.owner == window {
            ownershipTime = event.timestamp
            // An earlier drag's giving it up may have been heard in between.
            ownsSelection = offered != nil
            return
        }
        ownsSelection = false
        endXDrag()
        // As a Wayland client's drag does, one begins in a press the client
        // holds.
        if event.owner != 0, driver.pressIsOnX11Window { xDrag = XDrag() }
    }

    /// The pointer moved, over an X window or not.
    package func pointerMoved(overX11Window: Bool) {
        guard let xDrag, xDrag.releasedNs == nil else { return }
        show(cover: !overX11Window, for: xDrag)
    }

    /// The press that held the pointer ended.
    package func pressEnded() {
        guard let xDrag, xDrag.releasedNs == nil else { return }
        if xDrag.source == nil {
            endXDrag()
        } else {
            xDrag.releasedNs = XwaylandSelectionTransfers.nowNs()
        }
    }

    private func show(cover shows: Bool, for drag: XDrag) {
        guard drag.coverShows != shows else { return }
        drag.coverShows = shows
        unsafe io.write { [cover] conn in
            var place = [
                UInt32(bitPattern: shows ? 0 : Self.aside), XCB_STACK_MODE_ABOVE.rawValue,
            ]
            _ = unsafe xcb_configure_window(
                conn, cover,
                UInt16(XCB_CONFIG_WINDOW_X.rawValue | XCB_CONFIG_WINDOW_STACK_MODE.rawValue),
                &place)
        }
    }

    private func endXDrag() {
        guard let xDrag else { return }
        show(cover: false, for: xDrag)
        self.xDrag = nil
        guard let source = xDrag.source else { return }
        exchange.cancelDrag(source)
        // A receiver too old to say that it finished has had its time.
        finish(source, taken: source.delivered)
        transfers.endReading(atoms[.XdndSelection])
    }

    private typealias Data = (UInt32, UInt32, UInt32, UInt32, UInt32)

    private func entered(_ data: Data) {
        guard let drag = xDrag else { return }
        let sender = data.0
        let listed = data.1 & 1 != 0
        unsafe io.request({ [atoms] conn in
            // Three types fit the message, and a longer list is a property.
            let targets =
                listed
                ? unsafe XSelectionAtoms.list(
                    conn, window: sender, property: atoms[.XdndTypeList], deletes: false,
                    atoms: atoms)
                : [data.2, data.3, data.4].filter { $0 != 0 }
            return unsafe XSelectionAtoms.named(conn, targets)
        }) { [weak self, weak drag] targets in
            guard let self, let drag, drag === self.xDrag else { return }
            let source = Source(
                window: sender, content: XwaylandOfferedContent(targets), drag: self)
            if let previous = drag.source { self.exchange.cancelDrag(previous) }
            drag.source = source
            self.exchange.beginDrag(from: source)
        }
    }

    private func moved(_ data: Data) {
        guard let source = xDrag?.source, source.window == data.0, !source.isDropped else {
            // The client waits for an answer before it goes on.
            send(.XdndStatus, to: data.0, from: cover)
            return
        }
        source.time = data.3
        // A target may always copy what it was asked to move.
        let actions = XdndMessage.action(data.4, atoms).union(.copy)
        if actions != source.dragActions {
            source.dragActions = actions
            exchange.dragActionsChanged(source)
        }
        let point = XdndMessage.point(data.2)
        let scale = driver.pixelsPerPoint
        exchange.moveDrag(
            source, x: Double(point.x) / scale, y: Double(point.y) / scale, timeMsec: data.3)
        answer(source)
    }

    /// Tell the X client whether a drop would be taken, whenever that may
    /// have changed: it goes by the last answer when the user lets go.
    fileprivate func answer(_ source: Source) {
        guard source === xDrag?.source, !source.isDropped else { return }
        let takes = exchange.takesDrop(of: source)
        // The second bit asks for every motion, wherever it is.
        send(
            .XdndStatus, to: source.window, from: cover, takes ? 3 : 2, 0, 0,
            takes ? XdndMessage.atom(source.selected, atoms) : 0)
    }

    private func left(_ sender: xcb_window_t) {
        guard let drag = xDrag, let source = drag.source, source.window == sender,
            !source.isDropped
        else { return }
        drag.source = nil
        exchange.cancelDrag(source)
        if drag.releasedNs != nil { endXDrag() }
    }

    private func dropped(_ data: Data) {
        guard let drag = xDrag, let source = drag.source, source.window == data.0,
            !source.isDropped
        else {
            send(.XdndFinished, to: data.0, from: cover)
            return
        }
        source.isDropped = true
        source.time = data.2
        drag.releasedNs = drag.releasedNs ?? XwaylandSelectionTransfers.nowNs()
        show(cover: false, for: drag)
        exchange.dropDrag(source)
    }

    /// The Wayland side is done with `source`.
    fileprivate func finish(_ source: Source, taken: Bool) {
        guard source.isDropped, !source.finished else { return }
        source.finished = true
        send(
            .XdndFinished, to: source.window, from: cover, taken ? 1 : 0,
            taken ? XdndMessage.atom(source.selected, atoms) : 0)
        guard source === xDrag?.source else { return }
        xDrag?.source = nil
        endXDrag()
    }

    // ── a Wayland client's drag, over X windows ───────────────────────────────

    /// An X client asks for what a Wayland client drags.
    func selectionRequest(_ event: xcb_selection_request_event_t) {
        guard event.owner == window, ownsSelection, let source = offered else {
            transfers.refuse(event)
            return
        }
        transfers.answer(event, from: source, ownedSince: ownershipTime) {
            [weak self, weak source] in
            source.map { self?.offered === $0 } ?? false
        }
    }

    /// `window` is gone.
    func windowDestroyed(_ window: xcb_window_t) {
        if target?.surface.windowID == window { abandonTarget() }
    }

    /// Send the target what it has yet to hear, one place at a time.
    private func advance(_ target: Target) {
        guard target === self.target, target.version != nil, !target.awaitsAnswer,
            !target.dropped, let source = offered
        else { return }
        let window = target.surface.windowID
        if let place = target.place {
            target.place = nil
            target.awaitsAnswer = true
            send(
                .XdndPosition, to: window, from: self.window, 0, place.word, place.timeMsec,
                XdndMessage.proposal(source.dragActions, atoms))
        } else if target.releasedNs != nil {
            guard target.accepted != nil else {
                abandonTarget()
                return
            }
            target.dropped = true
            source.dragDropped()
            send(.XdndDrop, to: window, from: self.window, 0, ownershipTime)
        }
    }

    private func answered(_ data: Data) {
        guard let target, let source = offered, data.0 == target.surface.windowID,
            !target.dropped
        else { return }
        target.awaitsAnswer = false
        let accepted = data.1 & 1 != 0 ? XdndMessage.action(data.4, atoms) : nil
        if accepted != target.accepted {
            target.accepted = accepted
            // XDND never says which type the window will ask for.
            source.dragAccepted(accepted == nil ? nil : source.selectionMimeTypes.first)
            source.dragSelected(accepted ?? [])
        }
        advance(target)
    }

    private func finished(_ data: Data) {
        guard let target, target.dropped, data.0 == target.surface.windowID else { return }
        // Before version 5 the message says nothing of the outcome.
        if let version = target.version, version >= 5, data.1 & 1 == 0 {
            abandonTarget()
            return
        }
        self.target = nil
        guard let source = offered else { return }
        source.dragFinished()
        exchange.dragSettled(source)
    }

    /// The window will not take the drag. One already let go has no other.
    private func abandonTarget() {
        guard let target else { return }
        self.target = nil
        if target.version != nil, !target.dropped {
            send(.XdndLeave, to: target.surface.windowID, from: window)
        }
        guard target.releasedNs != nil, let source = offered else { return }
        source.dragCancelled()
        exchange.dragSettled(source)
    }
}

extension XwaylandDrag: XDropTarget {
    package func dragEntered(windowID: UInt64, source: any DragSource) {
        let isNew = offered !== source
        offered = source
        guard let surface = surface(windowID) else { return }
        let target = Target(surface)
        self.target = target
        if isNew || !ownsSelection {
            ownsSelection = true
            unsafe io.write { [window, atoms] in
                _ = unsafe xcb_set_selection_owner($0, window, atoms[.XdndSelection], 0)
            }
        }
        transfers.atoms(for: source.selectionMimeTypes) { [weak self, weak target] types in
            guard let self, let target, target === self.target else { return }
            self.transfers.write(
                types, type: self.atoms[.ATOM], to: self.atoms[.XdndTypeList], of: self.window)
            self.enter(target, types: types)
        }
    }

    /// Tell a window that takes drops that one is over it.
    private func enter(_ target: Target, types: [xcb_atom_t]) {
        let window = target.surface.windowID
        unsafe io.request({ [atoms] conn in
            unsafe XSelectionAtoms.list(
                conn, window: window, property: atoms[.XdndAware], deletes: false, atoms: atoms
            ).first
        }) { [weak self, weak target] version in
            guard let self, let target, target === self.target else { return }
            guard let version, version >= 3 else {
                // It takes no drops.
                if target.releasedNs != nil { self.abandonTarget() } else { self.target = nil }
                return
            }
            let spoken = min(version, XdndMessage.version)
            target.version = spoken
            let first = types + [0, 0, 0]
            self.send(
                .XdndEnter, to: window, from: self.window,
                spoken << 24 | (types.count > 3 ? 1 : 0), first[0], first[1], first[2])
            self.advance(target)
        }
    }

    package func dragMoved(x: Double, y: Double, timeMsec: UInt32) {
        guard let target else { return }
        let scale = driver.pixelsPerPoint
        target.place = (
            XdndMessage.word(
                x: Int(target.surface.x) + Int((x * scale).rounded(.down)),
                y: Int(target.surface.y) + Int((y * scale).rounded(.down))), timeMsec
        )
        advance(target)
    }

    package func dragLeft() { abandonTarget() }

    package func dragDropped() {
        guard let target else {
            if let source = offered {
                source.dragCancelled()
                exchange.dragSettled(source)
            }
            return
        }
        target.releasedNs = XwaylandSelectionTransfers.nowNs()
        advance(target)
    }

    package func dragEnded() {
        if let target {
            self.target = nil
            if target.version != nil, !target.dropped {
                send(.XdndLeave, to: target.surface.windowID, from: window)
            }
        }
        offered = nil
        guard ownsSelection else { return }
        ownsSelection = false
        unsafe io.write { [atoms, ownershipTime] in
            _ = unsafe xcb_set_selection_owner($0, 0, atoms[.XdndSelection], ownershipTime)
        }
    }
}
