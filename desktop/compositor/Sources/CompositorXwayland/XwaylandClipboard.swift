import CompositorServerTypes
// The clipboard between X clients and Wayland clients.
//
// X keeps a selection in the X server: its owner is a window. Wayland keeps it
// in the compositor: a source. The desktop has one clipboard, so this stands
// in on each side for the owner on the other:
//
// - While a Wayland client's source is the selection, this owns the X
//   selection and answers X requests for it from the source.
// - While an X client owns the X selection, a source of this type is the
//   Wayland selection, and a paste converts the X selection.
//
// `XwaylandSelectionTransfers` carries the content across.

@unsafe import Glibc
@unsafe import CompositorXcbC
import BitmeadowDiagnostics

/// The Wayland selection while an X client owns the X selection.
@MainActor
final class XwaylandSelectionSource: SelectionSource {
    let selectionMimeTypes: [String]
    /// The X target each offered MIME type converts to.
    fileprivate let targets: [String: xcb_atom_t]
    private weak var clipboard: XwaylandClipboard?

    fileprivate init(content: XwaylandOfferedContent, clipboard: XwaylandClipboard) {
        self.selectionMimeTypes = content.mimeTypes
        self.targets = content.targets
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
@safe final class XwaylandClipboard: SelectionObserver {
    private let io: XIO
    private let atoms: AtomTable
    private let transfers: XwaylandSelectionTransfers
    private let dataDevice: any ClipboardSelection
    /// Whether an X window holds the seat's keyboard focus.
    private let xWindowFocused: @MainActor () -> Bool
    private let log = BitmeadowLogger(subsystem: "xwm")

    /// The window that owns the X selection for a Wayland source.
    private let window: xcb_window_t
    private var ownsSelection = false
    private var ownershipTime: xcb_timestamp_t = 0
    /// The Wayland selection while an X client owns the X one.
    private var xSource: XwaylandSelectionSource?
    /// Each new owner converts onto a fresh XID. A previous owner's
    /// late SelectionNotify can never publish the new owner's targets.
    private var targetWindow: UInt32?
    private var selectionRevision: UInt64 = 0

    init(
        io: XIO, window: UInt32, atoms: AtomTable, transfers: XwaylandSelectionTransfers,
        dataDevice: any ClipboardSelection, xWindowFocused: @escaping @MainActor () -> Bool
    ) {
        self.io = io
        self.atoms = atoms
        self.transfers = transfers
        self.dataDevice = dataDevice
        self.xWindowFocused = xWindowFocused
        self.window = window
        transfers.createWindow(window)
        unsafe io.write { unsafe hearOwner(of: atoms[.CLIPBOARD], window: window, $0) }
        dataDevice.addSelectionObserver(self)
        clipboardSelectionChanged(dataDevice.currentSelection)
    }

    /// The X server is going away, and with it the Wayland selection if an X
    /// client owned it.
    func shutDown() { dropXSource() }

    /// Whether `window` is one of this type's own, which is no client's.
    func owns(_ window: xcb_window_t) -> Bool {
        window == self.window || window == targetWindow
    }

    // ── a Wayland source, offered to X clients ────────────────────────────────

    func clipboardSelectionChanged(_ source: (any SelectionSource)?) {
        if let source, source === xSource { return }
        retireTargetWindow()
        selectionRevision &+= 1
        if source != nil {
            unsafe io.write { [window, atoms] in
                _ = unsafe xcb_set_selection_owner($0, window, atoms[.CLIPBOARD], 0)
            }
            ownsSelection = true
        } else if ownsSelection {
            unsafe io.write { [atoms, ownershipTime] in
                _ = unsafe xcb_set_selection_owner($0, 0, atoms[.CLIPBOARD], ownershipTime)
            }
            ownsSelection = false
        }
    }

    /// An X client asks the selection's owner, this window, to convert it.
    func selectionRequest(_ event: xcb_selection_request_event_t) {
        // An X client reads the clipboard as a Wayland client does: while one
        // of its windows holds keyboard focus.
        guard event.owner == window, ownsSelection, let source = dataDevice.currentSelection,
            source !== xSource, xWindowFocused()
        else {
            transfers.refuse(event)
            return
        }
        let revision = selectionRevision
        transfers.answer(event, from: source, ownedSince: ownershipTime) { [weak self] in
            guard let self else { return false }
            return self.selectionRevision == revision && self.xWindowFocused()
        }
    }

    // ── an X owner, offered to Wayland clients ────────────────────────────────

    /// The X selection's owner changed.
    func ownerChanged(_ event: xcb_xfixes_selection_notify_event_t) {
        retireTargetWindow()
        selectionRevision &+= 1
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
        let revision = selectionRevision
        unsafe io.request({ unsafe xcb_generate_id($0) }) {
            [weak self, time = event.timestamp] id in
            guard let self, revision == self.selectionRevision, id != 0, id != .max else { return }
            self.targetWindow = id
            self.transfers.createWindow(id)
            unsafe self.io.write { [atoms = self.atoms] conn in
                _ = unsafe xcb_convert_selection(
                    conn, id, atoms[.CLIPBOARD],
                    atoms[.TARGETS], atoms[._BITMEADOW_SELECTION], time)
            }
        }
    }

    private func retireTargetWindow() {
        guard let targetWindow else { return }
        self.targetWindow = nil
        unsafe io.write { _ = unsafe xcb_destroy_window($0, targetWindow) }
    }

    /// The owner answered with its targets. Returns whether the answer was to
    /// this type.
    func selectionNotify(_ event: xcb_selection_notify_event_t) -> Bool {
        guard event.requestor == targetWindow else { return false }
        guard event.target == atoms[.TARGETS] else { return true }
        if event.property == atoms[._BITMEADOW_SELECTION] { adoptOwnerTargets(event.requestor) }
        retireTargetWindow()
        return true
    }

    /// Offer Wayland clients what the X owner's list of targets names.
    private func adoptOwnerTargets(_ window: UInt32) {
        let revision = selectionRevision
        unsafe io.request({ [window, atoms] in
            unsafe XSelectionAtoms.targets(
                $0, window: window, property: atoms[._BITMEADOW_SELECTION], deletes: true,
                atoms: atoms)
        }) { [weak self] listed in
            guard let self, self.selectionRevision == revision,
                !self.ownsSelection, self.xWindowFocused()
            else { return }
            let content = XwaylandOfferedContent(listed)
            guard !content.mimeTypes.isEmpty else { return }
            let source = XwaylandSelectionSource(content: content, clipboard: self)
            self.xSource = source
            self.dataDevice.setSelection(source)
        }
    }

    /// A Wayland client pastes `mimeType` of the X owner's selection into
    /// `pipe`, which this call owns.
    fileprivate func convert(
        from source: XwaylandSelectionSource, mimeType: String, into pipe: Int32
    ) {
        guard source === xSource, let target = source.targets[mimeType] else {
            close(pipe)
            return
        }
        transfers.convert(atoms[.CLIPBOARD], to: target, time: 0, into: pipe)
    }

    /// Another source replaced `source` as the Wayland selection.
    fileprivate func sourceReplaced(_ source: XwaylandSelectionSource) {
        guard source === xSource else { return }
        xSource = nil
        transfers.endReading(atoms[.CLIPBOARD])
    }

    private func dropXSource() {
        transfers.endReading(atoms[.CLIPBOARD])
        guard let source = xSource else { return }
        xSource = nil
        dataDevice.selectionSourceDestroyed(source)
    }
}

/// Hear on `window` who owns `selection`.
@unsafe func hearOwner(
    of selection: xcb_atom_t, window: xcb_window_t, _ conn: OpaquePointer
) {
    let changes =
        XCB_XFIXES_SELECTION_EVENT_MASK_SET_SELECTION_OWNER.rawValue
        | XCB_XFIXES_SELECTION_EVENT_MASK_SELECTION_WINDOW_DESTROY.rawValue
        | XCB_XFIXES_SELECTION_EVENT_MASK_SELECTION_CLIENT_CLOSE.rawValue
    _ = unsafe xcb_xfixes_select_selection_input(conn, window, selection, changes)
}
