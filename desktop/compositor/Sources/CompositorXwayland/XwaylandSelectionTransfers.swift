import CompositorServerTypes
// The content of X selections on its way between X clients and Wayland ones:
// the clipboard's, and a drag's.
//
// In X a transfer is a conversion the selection's owner writes into a property
// on the requestor's window. In Wayland it is a pipe the source writes. Each
// transfer here has a property on one side and a pipe on the other.
//
// Every pipe is non-blocking and serviced from the compositor loop, and a
// transfer holds one piece at a time, so neither a client that stops reading
// nor one that stops writing holds the compositor or its memory. A transfer
// that makes no progress for `stallLimitNs` ends.

@unsafe import Glibc
@unsafe import CompositorXcbC
import LinuxPrimitives

/// What an X owner offers Wayland clients.
struct XwaylandOfferedContent {
    private(set) var mimeTypes: [String] = []
    /// The X target each MIME type converts to.
    private(set) var targets: [String: xcb_atom_t] = [:]

    /// The content types among an owner's named targets.
    init(_ listed: [(String, xcb_atom_t)]) {
        for (name, target) in listed {
            guard let mimeType = XwaylandSelectionTargets.mimeType(offeredForTarget: name),
                targets[mimeType] == nil
            else { continue }
            targets[mimeType] = target
            mimeTypes.append(mimeType)
        }
    }
}

@MainActor
@safe package final class XwaylandSelectionTransfers {
    /// One property write or read, and the most content a transfer holds.
    nonisolated static let pieceBytes = 64 * 1024
    /// The transfers in flight in each direction; a request past it is refused.
    static let maximumTransfers = 16
    /// The content types one selection offers across the bridge.
    nonisolated static let maximumTargets = 64
    nonisolated static let maximumNameBytes = 255
    /// How long a transfer may go without progress.
    static let stallLimitNs: UInt64 = 10_000_000_000

    /// A Wayland source's content going to an X requestor.
    private final class Outgoing {
        let request: xcb_selection_request_event_t
        let property: xcb_atom_t
        /// The pipe the source writes, -1 once it closed its end.
        var pipe: Int32
        var content = XwaylandOutgoingContent(pieceBytes: XwaylandSelectionTransfers.pieceBytes)
        var lastProgressNs: UInt64

        var requestor: xcb_window_t { request.requestor }

        init(
            request: xcb_selection_request_event_t, property: xcb_atom_t, pipe: Int32,
            nowNs: UInt64
        ) {
            self.request = request
            self.property = property
            self.pipe = pipe
            self.lastProgressNs = nowNs
        }
    }

    /// An X owner's content going to a Wayland receiver.
    private final class Incoming {
        let selection: xcb_atom_t
        /// The transfer's own window: the conversion lands on its property.
        var window: xcb_window_t = 0
        /// The pipe the receiver reads.
        let pipe: Int32
        var content = XwaylandIncomingContent(
            pieceWords: UInt32(XwaylandSelectionTransfers.pieceBytes / 4))
        /// What was read from the property, and how much of it is written.
        var pending: [UInt8] = []
        var written = 0
        var lastProgressNs: UInt64

        init(selection: xcb_atom_t, pipe: Int32, nowNs: UInt64) {
            self.selection = selection
            self.pipe = pipe
            self.lastProgressNs = nowNs
        }
    }

    private let io: XIO
    private let atoms: AtomTable
    private let rootWindow: xcb_window_t
    private let rootVisual: xcb_visualid_t
    /// Whether the window manager already hears `window`'s property changes.
    private let isManaged: @MainActor (xcb_window_t) -> Bool
    private var outgoing: [Outgoing] = []
    private var incoming: [Incoming] = []
    private var scratch = [UInt8](repeating: 0, count: XwaylandSelectionTransfers.pieceBytes)

    init(
        io: XIO, atoms: AtomTable, rootWindow: xcb_window_t, rootVisual: xcb_visualid_t,
        isManaged: @escaping @MainActor (xcb_window_t) -> Bool
    ) {
        self.io = io
        self.atoms = atoms
        self.rootWindow = rootWindow
        self.rootVisual = rootVisual
        self.isManaged = isManaged
    }

    /// The X server is going away: end every transfer.
    func shutDown() {
        for transfer in outgoing where transfer.pipe >= 0 { close(transfer.pipe) }
        outgoing.removeAll()
        for transfer in incoming { finish(transfer) }
    }

    /// Whether `window` is a transfer's own, which is no client's.
    func owns(_ window: xcb_window_t) -> Bool { incoming.contains { $0.window == window } }

    // ── a Wayland source, read by X clients ───────────────────────────────────

    /// Answer an X client that asks for what `source` offers, for a selection
    /// this connection has owned since `ownedSince`. The request is refused if
    /// `isCurrent` no longer holds once its names are known.
    func answer(
        _ event: xcb_selection_request_event_t, from source: any SelectionSource,
        ownedSince: xcb_timestamp_t, while isCurrent: @escaping @MainActor () -> Bool
    ) {
        // A requestor older than ICCCM names no property: the target names it.
        let property = event.property == 0 ? event.target : event.property
        let target = event.target
        switch target {
        case atoms[.TARGETS]:
            atoms(for: source.selectionMimeTypes) { [weak self] resolved in
                guard let self else { return }
                guard isCurrent() else { self.refuse(event); return }
                var targets = [self.atoms[.TARGETS], self.atoms[.TIMESTAMP]]
                for atom in resolved where !targets.contains(atom) { targets.append(atom) }
                self.write(targets, type: self.atoms[.ATOM], to: property, of: event.requestor)
                self.announce(event, property: property)
            }
        case atoms[.TIMESTAMP]:
            write([ownedSince], type: atoms[.INTEGER], to: property, of: event.requestor)
            announce(event, property: property)
        default:
            unsafe io.request({ unsafe XSelectionAtoms.name($0, of: target) }) {
                [weak self, weak source] name in
                guard let self else { return }
                guard isCurrent(), self.outgoing.count < Self.maximumTransfers, let name,
                    let source,
                    let mime = XwaylandSelectionTargets.mimeTypes(servingTarget: name).first(
                        where: { source.selectionMimeTypes.contains($0) })
                else { self.refuse(event); return }
                self.serve(event, property: property, source: source, mimeType: mime)
            }
        }
    }

    /// The targets X clients know `mimeTypes` by, in their order.
    func atoms(
        for mimeTypes: [String], then body: @escaping @MainActor @Sendable ([xcb_atom_t]) -> Void
    ) {
        let names = mimeTypes.prefix(Self.maximumTargets).flatMap {
            XwaylandSelectionTargets.targetNames(forMIMEType: $0)
        }.filter { $0.utf8.count <= Self.maximumNameBytes }
        unsafe io.request(
            { conn in names.compactMap { unsafe XSelectionAtoms.atom(conn, named: $0) } },
            then: body)
    }

    private func serve(
        _ event: xcb_selection_request_event_t, property: UInt32,
        source: any SelectionSource, mimeType: String
    ) {
        var ends: [Int32] = [-1, -1]
        guard unsafe pipe2(&ends, O_CLOEXEC) == 0 else {
            refuse(event)
            return
        }
        _ = fcntl(ends[0], F_SETFL, O_NONBLOCK)
        outgoing.append(
            Outgoing(request: event, property: property, pipe: ends[0], nowNs: Self.nowNs()))
        source.sendSelection(mime: mimeType, fd: ends[1])
    }

    /// Read what the source wrote, as far as the transfer has room.
    private func fill(_ transfer: Outgoing) {
        while transfer.pipe >= 0, transfer.content.capacity > 0 {
            let capacity = transfer.content.capacity
            let count = scratch.withUnsafeMutableBytes {
                unsafe read(transfer.pipe, $0.baseAddress, capacity)
            }
            if count > 0 {
                transfer.content.append(scratch[..<count])
                transfer.lastProgressNs = Self.nowNs()
            } else if count == 0 {
                close(transfer.pipe)
                transfer.pipe = -1
                transfer.content.end()
            } else if errno == EAGAIN {
                break
            } else if errno != EINTR {
                abandon(transfer)
                return
            }
        }
        advance(transfer)
    }

    /// Write what the transfer has ready into the requestor's property.
    private func advance(_ transfer: Outgoing) {
        let type = transfer.request.target
        while true {
            switch transfer.content.next() {
            case .wait:
                return
            case .whole(let bytes):
                write(bytes, type: type, to: transfer.property, of: transfer.requestor)
                announce(transfer.request, property: transfer.property)
                remove(transfer)
                return
            case .beginIncrement:
                // The requestor's deletions of the property pace the pieces.
                hearPropertyChanges(of: transfer.requestor, true)
                write(
                    [UInt32(Self.pieceBytes)], type: atoms[.INCR], to: transfer.property,
                    of: transfer.requestor)
                announce(transfer.request, property: transfer.property)
            case .piece(let bytes):
                write(bytes, type: type, to: transfer.property, of: transfer.requestor)
                if bytes.isEmpty {
                    remove(transfer)
                    return
                }
            }
        }
    }

    /// End a transfer that cannot go on. A conversion not yet announced is
    /// refused; one already under way has no way to report failure, so the
    /// requestor's own patience ends it.
    private func abandon(_ transfer: Outgoing) {
        if !transfer.content.isIncremental { refuse(transfer.request) }
        remove(transfer)
    }

    private func remove(_ transfer: Outgoing) {
        if transfer.pipe >= 0 {
            close(transfer.pipe)
            transfer.pipe = -1
        }
        outgoing.removeAll { $0 === transfer }
        if transfer.content.isIncremental,
            !outgoing.contains(where: {
                $0.requestor == transfer.requestor && $0.content.isIncremental
            })
        {
            hearPropertyChanges(of: transfer.requestor, false)
        }
    }

    // ── an X owner, read by Wayland clients ───────────────────────────────────

    /// Convert `selection` to `target` into `pipe`, which this call owns.
    func convert(
        _ selection: xcb_atom_t, to target: xcb_atom_t, time: xcb_timestamp_t, into pipe: Int32
    ) {
        let flags = fcntl(pipe, F_GETFL)
        guard incoming.count < Self.maximumTransfers,
            flags >= 0, fcntl(pipe, F_SETFL, flags | O_NONBLOCK) == 0
        else {
            close(pipe)
            return
        }
        let transfer = Incoming(selection: selection, pipe: pipe, nowNs: Self.nowNs())
        incoming.append(transfer)
        unsafe io.request({ unsafe xcb_generate_id($0) }) { [weak self, weak transfer] id in
            guard let self, let transfer, self.incoming.contains(where: { $0 === transfer }) else {
                return
            }
            guard id != 0, id != .max else { self.finish(transfer); return }
            transfer.window = id
            self.createWindow(id)
            unsafe self.io.write { [atoms = self.atoms] conn in
                _ = unsafe xcb_convert_selection(
                    conn, id, selection, target, atoms[._BITMEADOW_SELECTION], time)
            }
        }
    }

    /// `selection` has another owner: what was being read of the last one is
    /// gone.
    func endReading(_ selection: xcb_atom_t) {
        for transfer in incoming where transfer.selection == selection { finish(transfer) }
    }

    /// Whether content of `selection` is crossing, in either direction.
    func carries(_ selection: xcb_atom_t) -> Bool {
        incoming.contains { $0.selection == selection }
            || outgoing.contains { $0.request.selection == selection }
    }

    /// A conversion this type asked for was answered.
    func selectionNotify(_ event: xcb_selection_notify_event_t) {
        guard event.requestor != 0,
            let transfer = incoming.first(where: { $0.window == event.requestor })
        else { return }
        guard event.property != 0 else {
            // The owner refused the conversion.
            finish(transfer)
            return
        }
        transfer.content.valueWritten()
        transfer.lastProgressNs = Self.nowNs()
        deliver(transfer)
    }

    /// Write what was read into the receiver's pipe, then read on.
    private func deliver(_ transfer: Incoming) {
        while true {
            while transfer.written < transfer.pending.count {
                let count = transfer.pending.withUnsafeBytes {
                    unsafe Glibc.write(
                        transfer.pipe, $0.baseAddress! + transfer.written,
                        $0.count - transfer.written)
                }
                if count > 0 {
                    transfer.written += count
                    transfer.lastProgressNs = Self.nowNs()
                } else if count < 0, errno == EAGAIN {
                    return
                } else if count == 0 || errno != EINTR {
                    // The receiver closed its end.
                    finish(transfer)
                    return
                }
            }
            transfer.pending.removeAll(keepingCapacity: true)
            transfer.written = 0
            switch transfer.content.next() {
            case .wait:
                return
            case .finish:
                finish(transfer)
                return
            case .delete:
                unsafe io.write { [window = transfer.window, atoms] in
                    _ = unsafe xcb_delete_property($0, window, atoms[._BITMEADOW_SELECTION])
                }
            case .read(let offsetWords):
                let window = transfer.window
                let words = transfer.content.pieceWords
                unsafe io.request({ [atoms] conn in
                    unsafe XSelectionPiece.read(
                        conn, window: window, property: atoms[._BITMEADOW_SELECTION],
                        offset: offsetWords, words: words)
                }) { [weak self, weak transfer] piece in
                    guard let self, let transfer,
                        self.incoming.contains(where: { $0 === transfer })
                    else { return }
                    guard let piece else { self.finish(transfer); return }
                    if transfer.content.read(
                        byteCount: piece.bytes.count, bytesAfter: piece.after,
                        isHeader: piece.type == self.atoms[.INCR])
                    {
                        transfer.pending = piece.bytes
                    }
                    self.deliver(transfer)
                }
                return
            }
        }
    }

    private func finish(_ transfer: Incoming) {
        guard incoming.contains(where: { $0 === transfer }) else { return }
        incoming.removeAll { $0 === transfer }
        close(transfer.pipe)
        if transfer.window != 0 {
            unsafe io.write { [window = transfer.window] in
                _ = unsafe xcb_destroy_window($0, window)
            }
        }
    }

    // ── both directions ───────────────────────────────────────────────────────

    /// A property changed on a window whose changes this connection hears.
    func propertyNotify(_ event: xcb_property_notify_event_t) {
        if UInt32(event.state) == XCB_PROPERTY_DELETE.rawValue {
            guard
                let transfer = outgoing.first(where: {
                    $0.requestor == event.window && $0.property == event.atom
                        && $0.content.isIncremental
                })
            else { return }
            transfer.content.propertyTaken()
            transfer.lastProgressNs = Self.nowNs()
            advance(transfer)
        } else if event.atom == atoms[._BITMEADOW_SELECTION],
            let transfer = incoming.first(where: { $0.window == event.window }),
            transfer.content.isIncremental
        {
            transfer.content.valueWritten()
            transfer.lastProgressNs = Self.nowNs()
            deliver(transfer)
        }
    }

    /// The pipes to wait on: a source's while its transfer has room, a
    /// receiver's while something is left to write to it.
    package var pipeInterests: [(fileDescriptor: Int32, events: Int16)] {
        outgoing.filter { $0.pipe >= 0 && $0.content.capacity > 0 }
            .map { ($0.pipe, Int16(POLLIN)) }
            + incoming.filter { $0.written < $0.pending.count }
            .map { ($0.pipe, Int16(POLLOUT)) }
    }

    /// `pipe` can be read, written, or was closed at its other end.
    package func pipeReady(_ pipe: Int32) {
        if let transfer = outgoing.first(where: { $0.pipe == pipe }) {
            fill(transfer)
        } else if let transfer = incoming.first(where: { $0.pipe == pipe }) {
            deliver(transfer)
        }
    }

    /// When the transfer that has waited longest ends for want of progress.
    var nextDeadlineNs: UInt64? {
        (outgoing.map(\.lastProgressNs) + incoming.map(\.lastProgressNs)).min().map {
            $0 + Self.stallLimitNs
        }
    }

    /// End every transfer that made no progress for `stallLimitNs`.
    func expire(nowNs: UInt64) {
        for transfer in outgoing where nowNs >= transfer.lastProgressNs + Self.stallLimitNs {
            abandon(transfer)
        }
        for transfer in incoming where nowNs >= transfer.lastProgressNs + Self.stallLimitNs {
            finish(transfer)
        }
    }

    // ── the X connection ──────────────────────────────────────────────────────

    static func nowNs() -> UInt64 { LinuxMonotonicClock.nowNanoseconds() }

    /// An unmapped window that hears its own property changes.
    func createWindow(_ id: xcb_window_t) {
        unsafe io.write { [rootWindow, rootVisual] conn in
            var mask: [UInt32] = [XCB_EVENT_MASK_PROPERTY_CHANGE.rawValue]
            _ = unsafe xcb_create_window(
                conn, 0 /* XCB_COPY_FROM_PARENT */, id, rootWindow, 0, 0, 10, 10, 0,
                UInt16(XCB_WINDOW_CLASS_INPUT_OUTPUT.rawValue), rootVisual,
                XCB_CW_EVENT_MASK.rawValue, &mask)
        }
    }

    /// Hear, or stop hearing, a requestor's property changes. The window
    /// manager already hears a managed window's.
    private func hearPropertyChanges(of window: xcb_window_t, _ hear: Bool) {
        guard !isManaged(window) else { return }
        unsafe io.write { conn in
            var mask: [UInt32] = [hear ? XCB_EVENT_MASK_PROPERTY_CHANGE.rawValue : 0]
            _ = unsafe xcb_change_window_attributes(conn, window, XCB_CW_EVENT_MASK.rawValue, &mask)
        }
    }

    private func write(
        _ bytes: [UInt8], type: xcb_atom_t, to property: xcb_atom_t, of window: xcb_window_t
    ) {
        unsafe io.write { conn in
            bytes.withUnsafeBytes {
                _ = unsafe xcb_change_property(
                    conn, UInt8(XCB_PROP_MODE_REPLACE.rawValue), window, property, type, 8,
                    UInt32($0.count), $0.baseAddress)
            }
        }
    }

    func write(
        _ words: [UInt32], type: xcb_atom_t, to property: xcb_atom_t, of window: xcb_window_t
    ) {
        unsafe io.write { conn in
            words.withUnsafeBytes {
                _ = unsafe xcb_change_property(
                    conn, UInt8(XCB_PROP_MODE_REPLACE.rawValue), window, property, type, 32,
                    UInt32(words.count), $0.baseAddress)
            }
        }
    }

    func refuse(_ request: xcb_selection_request_event_t) { announce(request, property: 0) }

    /// Tell the requestor its conversion is in `property`, or with no property
    /// that it was refused.
    private func announce(_ request: xcb_selection_request_event_t, property: xcb_atom_t) {
        var event = xcb_selection_notify_event_t()
        event.response_type = UInt8(XCB_SELECTION_NOTIFY)
        event.time = request.time
        event.requestor = request.requestor
        event.selection = request.selection
        event.target = request.target
        event.property = property
        // The X server reads a whole 32-byte event.
        var wire = [UInt8](repeating: 0, count: 32)
        wire.withUnsafeMutableBytes {
            unsafe $0.storeBytes(of: event, as: xcb_selection_notify_event_t.self)
        }
        unsafe io.write { [wire, requestor = request.requestor] conn in
            wire.withUnsafeBytes {
                _ = unsafe xcb_send_event(
                    conn, 0, requestor, 0, $0.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
        }
    }
}
