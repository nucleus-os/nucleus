import NucleusCompositorServerTypes
// The clipboard between X clients and Wayland clients.
//
// X keeps a selection in the X server: its owner is a window, and a paste is a
// conversion the owner writes into a property on the requestor's window.
// Wayland keeps it in the compositor: a source, and a paste is a pipe the
// source writes. The desktop has one clipboard, so this stands in on each side
// for the owner on the other:
//
// - While a Wayland client's source is the selection, this owns the X
//   selection, answers X requests for its targets, and copies what the source
//   writes into the requestor's property.
// - While an X client owns the X selection, a source of this type is the
//   Wayland selection, and a paste converts the X selection onto a window of
//   this type and copies the property into the receiver's pipe.
//
// Every pipe is non-blocking and serviced from the compositor loop, and a
// transfer holds one piece at a time, so neither a client that stops reading
// nor one that stops writing holds the compositor or its memory. A transfer
// that makes no progress for `stallLimitNs` ends.

@unsafe import Glibc
@unsafe import NucleusCompositorXcbC
import NucleusDiagnostics
import NucleusLinuxPrimitives

/// The Wayland selection while an X client owns the X selection.
@MainActor
final class XwaylandSelectionSource: SelectionSource {
    let selectionMimeTypes: [String]
    /// The X target each offered MIME type converts to.
    fileprivate let targets: [String: xcb_atom_t]
    private weak var clipboard: XwaylandClipboard?

    fileprivate init(
        mimeTypes: [String], targets: [String: xcb_atom_t], clipboard: XwaylandClipboard
    ) {
        self.selectionMimeTypes = mimeTypes
        self.targets = targets
        self.clipboard = clipboard
    }

    func sendSelection(mime: String, fd: Int32) {
        guard let clipboard else {
            close(fd)
            return
        }
        clipboard.convert(from: self, mimeType: mime, into: fd)
    }

    func selectionCancelled() {
        clipboard?.sourceReplaced(self)
    }
}

@MainActor
@safe package final class XwaylandClipboard: SelectionObserver {
    /// One property write or read, and the most content a transfer holds.
    nonisolated static let pieceBytes = 64 * 1024
    /// The transfers in flight in each direction; a request past it is refused.
    static let maximumTransfers = 16
    /// The content types one selection offers across the bridge.
    static let maximumTargets = 64
    static let maximumNameBytes = 255
    /// The atom names remembered; the memory starts over when it fills.
    static let maximumRememberedNames = 1_024
    /// How long a transfer may go without progress.
    static let stallLimitNs: UInt64 = 10_000_000_000

    /// A Wayland source's content going to an X requestor.
    private final class Outgoing {
        let requestor: xcb_window_t
        let property: xcb_atom_t
        let target: xcb_atom_t
        let time: xcb_timestamp_t
        /// The pipe the source writes, -1 once it closed its end.
        var pipe: Int32
        var content = XwaylandOutgoingContent(pieceBytes: XwaylandClipboard.pieceBytes)
        var lastProgressNs: UInt64

        init(
            requestor: xcb_window_t, property: xcb_atom_t, target: xcb_atom_t,
            time: xcb_timestamp_t, pipe: Int32, nowNs: UInt64
        ) {
            self.requestor = requestor
            self.property = property
            self.target = target
            self.time = time
            self.pipe = pipe
            self.lastProgressNs = nowNs
        }
    }

    /// An X owner's content going to a Wayland receiver.
    private final class Incoming {
        /// The transfer's own window: the conversion lands on its property.
        let window: xcb_window_t
        /// The pipe the receiver reads.
        let pipe: Int32
        var content = XwaylandIncomingContent(
            pieceWords: UInt32(XwaylandClipboard.pieceBytes / 4))
        /// What was read from the property, and how much of it is written.
        var pending: [UInt8] = []
        var written = 0
        var lastProgressNs: UInt64

        init(window: xcb_window_t, pipe: Int32, nowNs: UInt64) {
            self.window = window
            self.pipe = pipe
            self.lastProgressNs = nowNs
        }
    }

    private let conn: OpaquePointer
    private let atoms: AtomTable
    private let rootWindow: xcb_window_t
    private let rootVisual: xcb_visualid_t
    private let dataDevice: any ClipboardSelection
    /// Whether an X window holds the seat's keyboard focus.
    private let xWindowFocused: @MainActor () -> Bool
    /// Whether the window manager already hears `window`'s property changes.
    private let isManaged: @MainActor (xcb_window_t) -> Bool
    private let log = NucleusLogger(subsystem: "xwm")

    /// The window that owns the X selection for a Wayland source, and that
    /// an X owner's list of targets converts onto.
    private let window: xcb_window_t
    private var ownsSelection = false
    private var ownershipTime: xcb_timestamp_t = 0
    /// The Wayland selection while an X client owns the X one.
    private var xSource: XwaylandSelectionSource?
    private var awaitedTargetLists = 0
    private var outgoing: [Outgoing] = []
    private var incoming: [Incoming] = []
    private var atomsByName: [String: xcb_atom_t] = [:]
    private var namesByAtom: [xcb_atom_t: String] = [:]
    private var scratch = [UInt8](repeating: 0, count: XwaylandClipboard.pieceBytes)

    init(
        conn: OpaquePointer, atoms: AtomTable, rootWindow: xcb_window_t,
        rootVisual: xcb_visualid_t, dataDevice: any ClipboardSelection,
        xWindowFocused: @escaping @MainActor () -> Bool,
        isManaged: @escaping @MainActor (xcb_window_t) -> Bool
    ) {
        unsafe self.conn = conn
        self.atoms = atoms
        self.rootWindow = rootWindow
        self.rootVisual = rootVisual
        self.dataDevice = dataDevice
        self.xWindowFocused = xWindowFocused
        self.isManaged = isManaged
        self.window = unsafe xcb_generate_id(conn)
        createWindow(window)
        let changes =
            XCB_XFIXES_SELECTION_EVENT_MASK_SET_SELECTION_OWNER.rawValue
            | XCB_XFIXES_SELECTION_EVENT_MASK_SELECTION_WINDOW_DESTROY.rawValue
            | XCB_XFIXES_SELECTION_EVENT_MASK_SELECTION_CLIENT_CLOSE.rawValue
        _ = unsafe xcb_xfixes_select_selection_input(conn, window, atoms[.CLIPBOARD], changes)
        dataDevice.addSelectionObserver(self)
        clipboardSelectionChanged(dataDevice.currentSelection)
    }

    /// The X server is going away: end every transfer, and the Wayland
    /// selection too if an X client owned it.
    func shutDown() {
        for transfer in outgoing where transfer.pipe >= 0 { close(transfer.pipe) }
        outgoing.removeAll()
        dropXSource()
    }

    /// Whether `window` is one of this type's own, which is no client's.
    func owns(_ window: xcb_window_t) -> Bool {
        window == self.window || incoming.contains { $0.window == window }
    }

    // ── a Wayland source, offered to X clients ────────────────────────────────

    func clipboardSelectionChanged(_ source: (any SelectionSource)?) {
        if let source, source === xSource { return }
        if source != nil {
            _ = unsafe xcb_set_selection_owner(
                conn, window, atoms[.CLIPBOARD], 0 /* XCB_CURRENT_TIME */)
            ownsSelection = true
        } else if ownsSelection {
            _ = unsafe xcb_set_selection_owner(conn, 0, atoms[.CLIPBOARD], ownershipTime)
            ownsSelection = false
        }
        flush()
    }

    /// An X client asks the selection's owner, this window, to convert it.
    func selectionRequest(_ event: xcb_selection_request_event_t) {
        defer { flush() }
        // A requestor older than ICCCM names no property: the target names it.
        let property = event.property == 0 ? event.target : event.property
        // An X client reads the clipboard as a Wayland client does: while one
        // of its windows holds keyboard focus.
        guard event.owner == window, event.selection == atoms[.CLIPBOARD], ownsSelection,
            let source = dataDevice.currentSelection, source !== xSource, xWindowFocused()
        else {
            refuse(event)
            return
        }
        switch event.target {
        case atoms[.TARGETS]:
            var targets = [atoms[.TARGETS], atoms[.TIMESTAMP]]
            for mimeType in source.selectionMimeTypes.prefix(Self.maximumTargets) {
                let name = XwaylandSelectionTargets.targetName(forMIMEType: mimeType)
                if let target = atom(named: name), !targets.contains(target) {
                    targets.append(target)
                }
            }
            write(targets, type: atoms[.ATOM], to: property, of: event.requestor)
            announce(event, property: property)
        case atoms[.TIMESTAMP]:
            write([ownershipTime], type: atoms[.INTEGER], to: property, of: event.requestor)
            announce(event, property: property)
        default:
            guard outgoing.count < Self.maximumTransfers,
                let mimeType = mimeType(serving: event.target, from: source)
            else {
                refuse(event)
                return
            }
            var ends: [Int32] = [-1, -1]
            guard unsafe pipe2(&ends, O_CLOEXEC) == 0 else {
                refuse(event)
                return
            }
            _ = fcntl(ends[0], F_SETFL, O_NONBLOCK)
            outgoing.append(
                Outgoing(
                    requestor: event.requestor, property: property, target: event.target,
                    time: event.time, pipe: ends[0], nowNs: Self.nowNs()))
            source.sendSelection(mime: mimeType, fd: ends[1])
        }
    }

    private func mimeType(
        serving target: xcb_atom_t, from source: any SelectionSource
    ) -> String? {
        guard let name = name(of: target) else { return nil }
        let offered = source.selectionMimeTypes
        return XwaylandSelectionTargets.mimeTypes(servingTarget: name).first {
            offered.contains($0)
        }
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
        while true {
            switch transfer.content.next() {
            case .wait:
                return
            case .whole(let bytes):
                write(bytes, type: transfer.target, to: transfer.property, of: transfer.requestor)
                announce(transfer, property: transfer.property)
                remove(transfer)
                return
            case .beginIncrement:
                // The requestor's deletions of the property pace the pieces.
                hearPropertyChanges(of: transfer.requestor, true)
                write(
                    [UInt32(Self.pieceBytes)], type: atoms[.INCR], to: transfer.property,
                    of: transfer.requestor)
                announce(transfer, property: transfer.property)
            case .piece(let bytes):
                write(bytes, type: transfer.target, to: transfer.property, of: transfer.requestor)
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
        if !transfer.content.isIncremental {
            announce(transfer, property: 0)
        }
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

    // ── an X owner, offered to Wayland clients ────────────────────────────────

    /// The X selection's owner changed.
    func ownerChanged(_ event: xcb_xfixes_selection_notify_event_t) {
        guard event.selection == atoms[.CLIPBOARD] else { return }
        defer { flush() }
        if event.owner == window {
            ownershipTime = event.timestamp
            return
        }
        ownsSelection = false
        // Conversions now reach the new owner: what Wayland clients were
        // offered of the old one is gone.
        dropXSource()
        guard event.owner != 0 else { return }
        // An X client sets the clipboard as a Wayland client does: while one
        // of its windows holds keyboard focus.
        guard xWindowFocused() else {
            log.info("an X client without keyboard focus took the clipboard: not shared")
            return
        }
        awaitedTargetLists += 1
        _ = unsafe xcb_convert_selection(
            conn, window, atoms[.CLIPBOARD], atoms[.TARGETS], atoms[._NUCLEUS_SELECTION],
            event.timestamp)
    }

    /// A conversion this type asked for was answered.
    func selectionNotify(_ event: xcb_selection_notify_event_t) {
        guard event.selection == atoms[.CLIPBOARD] else { return }
        defer { flush() }
        if event.requestor == window {
            guard event.target == atoms[.TARGETS], awaitedTargetLists > 0 else { return }
            awaitedTargetLists -= 1
            if event.property != 0 { adoptOwnerTargets() }
            return
        }
        guard let transfer = incoming.first(where: { $0.window == event.requestor }) else {
            return
        }
        guard event.property != 0 else {
            // The owner refused the conversion.
            finish(transfer)
            return
        }
        transfer.content.valueWritten()
        transfer.lastProgressNs = Self.nowNs()
        deliver(transfer)
    }

    /// Offer Wayland clients what the X owner's list of targets names.
    private func adoptOwnerTargets() {
        let cookie = unsafe xcb_get_property(
            conn, 1 /* delete */, window, atoms[._NUCLEUS_SELECTION],
            xcb_atom_t(XCB_ATOM_ANY.rawValue), 0, 1_024)
        guard let reply = unsafe xcb_get_property_reply(conn, cookie, nil) else { return }
        defer { unsafe free(reply) }
        guard unsafe reply.pointee.type == atoms[.ATOM], unsafe reply.pointee.format == 32,
            let value = unsafe xcb_get_property_value(reply)
        else { return }
        let count = Int(unsafe xcb_get_property_value_length(reply)) / 4
        let listed = unsafe UnsafeRawBufferPointer(start: value, count: count * 4)
        var mimeTypes: [String] = []
        var targets: [String: xcb_atom_t] = [:]
        for index in 0..<count where mimeTypes.count < Self.maximumTargets {
            let target = unsafe listed.loadUnaligned(
                fromByteOffset: index * 4, as: xcb_atom_t.self)
            guard let name = name(of: target),
                let mimeType = XwaylandSelectionTargets.mimeType(offeredForTarget: name),
                targets[mimeType] == nil
            else { continue }
            targets[mimeType] = target
            mimeTypes.append(mimeType)
        }
        guard !mimeTypes.isEmpty else { return }
        let source = XwaylandSelectionSource(
            mimeTypes: mimeTypes, targets: targets, clipboard: self)
        xSource = source
        dataDevice.setSelection(source)
    }

    /// A Wayland client pastes `mimeType` of the X owner's selection into
    /// `pipe`, which this call owns.
    fileprivate func convert(
        from source: XwaylandSelectionSource, mimeType: String, into pipe: Int32
    ) {
        let flags = fcntl(pipe, F_GETFL)
        guard source === xSource, let target = source.targets[mimeType],
            incoming.count < Self.maximumTransfers,
            flags >= 0, fcntl(pipe, F_SETFL, flags | O_NONBLOCK) == 0
        else {
            close(pipe)
            return
        }
        let transfer = Incoming(
            window: unsafe xcb_generate_id(conn), pipe: pipe, nowNs: Self.nowNs())
        createWindow(transfer.window)
        incoming.append(transfer)
        _ = unsafe xcb_convert_selection(
            conn, transfer.window, atoms[.CLIPBOARD], target, atoms[._NUCLEUS_SELECTION],
            0 /* XCB_CURRENT_TIME */)
        flush()
    }

    /// Another source replaced `source` as the Wayland selection.
    fileprivate func sourceReplaced(_ source: XwaylandSelectionSource) {
        guard source === xSource else { return }
        xSource = nil
        for transfer in incoming { finish(transfer) }
    }

    private func dropXSource() {
        for transfer in incoming { finish(transfer) }
        guard let source = xSource else { return }
        xSource = nil
        dataDevice.selectionSourceDestroyed(source)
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
                _ = unsafe xcb_delete_property(conn, transfer.window, atoms[._NUCLEUS_SELECTION])
            case .read(let offsetWords):
                let cookie = unsafe xcb_get_property(
                    conn, 0, transfer.window, atoms[._NUCLEUS_SELECTION],
                    xcb_atom_t(XCB_ATOM_ANY.rawValue), offsetWords,
                    transfer.content.pieceWords)
                guard let reply = unsafe xcb_get_property_reply(conn, cookie, nil) else {
                    finish(transfer)
                    return
                }
                defer { unsafe free(reply) }
                let count = Int(unsafe xcb_get_property_value_length(reply))
                let isContent = transfer.content.read(
                    byteCount: count, bytesAfter: unsafe reply.pointee.bytes_after,
                    isHeader: unsafe reply.pointee.type == atoms[.INCR])
                if isContent, let value = unsafe xcb_get_property_value(reply) {
                    unsafe transfer.pending.append(
                        contentsOf: UnsafeRawBufferPointer(start: value, count: count))
                }
            }
        }
    }

    private func finish(_ transfer: Incoming) {
        guard incoming.contains(where: { $0 === transfer }) else { return }
        incoming.removeAll { $0 === transfer }
        close(transfer.pipe)
        _ = unsafe xcb_destroy_window(conn, transfer.window)
    }

    // ── both directions ───────────────────────────────────────────────────────

    /// A property changed on a window whose changes this connection hears.
    func propertyNotify(_ event: xcb_property_notify_event_t) {
        defer { flush() }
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
        } else if event.atom == atoms[._NUCLEUS_SELECTION],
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
        flush()
    }

    /// When the transfer that has waited longest ends for want of progress.
    package var nextDeadlineNs: UInt64? {
        (outgoing.map(\.lastProgressNs) + incoming.map(\.lastProgressNs)).min().map {
            $0 + Self.stallLimitNs
        }
    }

    /// End every transfer that made no progress for `stallLimitNs`.
    package func expire(nowNs: UInt64) {
        for transfer in outgoing where nowNs >= transfer.lastProgressNs + Self.stallLimitNs {
            abandon(transfer)
        }
        for transfer in incoming where nowNs >= transfer.lastProgressNs + Self.stallLimitNs {
            finish(transfer)
        }
        flush()
    }

    // ── the X connection ──────────────────────────────────────────────────────

    private static func nowNs() -> UInt64 { LinuxMonotonicClock.nowNanoseconds() }

    private func flush() { _ = unsafe xcb_flush(conn) }

    /// An unmapped window that hears its own property changes.
    private func createWindow(_ id: xcb_window_t) {
        var mask: [UInt32] = [XCB_EVENT_MASK_PROPERTY_CHANGE.rawValue]
        _ = unsafe xcb_create_window(
            conn, 0 /* XCB_COPY_FROM_PARENT */, id, rootWindow, 0, 0, 10, 10, 0,
            UInt16(XCB_WINDOW_CLASS_INPUT_OUTPUT.rawValue), rootVisual,
            XCB_CW_EVENT_MASK.rawValue, &mask)
    }

    /// Hear, or stop hearing, a requestor's property changes. The window
    /// manager already hears a managed window's.
    private func hearPropertyChanges(of window: xcb_window_t, _ hear: Bool) {
        guard !isManaged(window) else { return }
        var mask: [UInt32] = [hear ? XCB_EVENT_MASK_PROPERTY_CHANGE.rawValue : 0]
        _ = unsafe xcb_change_window_attributes(conn, window, XCB_CW_EVENT_MASK.rawValue, &mask)
    }

    private func write(
        _ bytes: [UInt8], type: xcb_atom_t, to property: xcb_atom_t, of window: xcb_window_t
    ) {
        bytes.withUnsafeBytes {
            _ = unsafe xcb_change_property(
                conn, UInt8(XCB_PROP_MODE_REPLACE.rawValue), window, property, type, 8,
                UInt32($0.count), $0.baseAddress)
        }
    }

    private func write(
        _ words: [UInt32], type: xcb_atom_t, to property: xcb_atom_t, of window: xcb_window_t
    ) {
        words.withUnsafeBytes {
            _ = unsafe xcb_change_property(
                conn, UInt8(XCB_PROP_MODE_REPLACE.rawValue), window, property, type, 32,
                UInt32(words.count), $0.baseAddress)
        }
    }

    private func refuse(_ request: xcb_selection_request_event_t) {
        announce(request, property: 0)
    }

    private func announce(_ request: xcb_selection_request_event_t, property: xcb_atom_t) {
        announce(
            requestor: request.requestor, target: request.target, property: property,
            time: request.time)
    }

    private func announce(_ transfer: Outgoing, property: xcb_atom_t) {
        announce(
            requestor: transfer.requestor, target: transfer.target, property: property,
            time: transfer.time)
    }

    /// Tell `requestor` its conversion is in `property`, or with no property
    /// that it was refused.
    private func announce(
        requestor: xcb_window_t, target: xcb_atom_t, property: xcb_atom_t,
        time: xcb_timestamp_t
    ) {
        var event = xcb_selection_notify_event_t()
        event.response_type = UInt8(XCB_SELECTION_NOTIFY)
        event.time = time
        event.requestor = requestor
        event.selection = atoms[.CLIPBOARD]
        event.target = target
        event.property = property
        // The X server reads a whole 32-byte event.
        var wire = [UInt8](repeating: 0, count: 32)
        wire.withUnsafeMutableBytes {
            unsafe $0.storeBytes(of: event, as: xcb_selection_notify_event_t.self)
        }
        wire.withUnsafeBytes {
            _ = unsafe xcb_send_event(
                conn, 0, requestor, 0, $0.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
    }

    private func remember(_ name: String, _ atom: xcb_atom_t) {
        if namesByAtom.count >= Self.maximumRememberedNames {
            namesByAtom.removeAll(keepingCapacity: true)
            atomsByName.removeAll(keepingCapacity: true)
        }
        namesByAtom[atom] = name
        atomsByName[name] = atom
    }

    private func atom(named name: String) -> xcb_atom_t? {
        if let atom = atomsByName[name] { return atom }
        let length = name.utf8.count
        guard length > 0, length <= Self.maximumNameBytes else { return nil }
        let cookie = name.withCString {
            unsafe xcb_intern_atom(conn, 0 /* create */, UInt16(length), $0)
        }
        guard let reply = unsafe xcb_intern_atom_reply(conn, cookie, nil) else { return nil }
        defer { unsafe free(reply) }
        let atom = unsafe reply.pointee.atom
        guard atom != 0 else { return nil }
        remember(name, atom)
        return atom
    }

    private func name(of atom: xcb_atom_t) -> String? {
        if let name = namesByAtom[atom] { return name }
        guard atom != 0 else { return nil }
        let cookie = unsafe xcb_get_atom_name(conn, atom)
        guard let reply = unsafe xcb_get_atom_name_reply(conn, cookie, nil) else { return nil }
        defer { unsafe free(reply) }
        let length = Int(unsafe xcb_get_atom_name_name_length(reply))
        guard length > 0, length <= Self.maximumNameBytes,
            let characters = unsafe xcb_get_atom_name_name(reply)
        else { return nil }
        let name = unsafe String(
            decoding: UnsafeRawBufferPointer(start: characters, count: length), as: UTF8.self)
        remember(name, atom)
        return name
    }
}
