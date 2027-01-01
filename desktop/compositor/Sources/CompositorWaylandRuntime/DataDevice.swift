import CompositorServerTypes
// wl_data_device_manager on the router — clipboard (selection) and drag-and-drop.
// The router owns the protocol mechanics: data_source mime accumulation, minting a
// data_offer for the focused client, relaying the receiving client's fd back to the
// source as a `send` event (the data pipe), and selection bookkeeping. Compositor
// policy — which client holds keyboard focus, and the drag grab/hit-testing — is a
// delegate seam wired to RouterDataDeviceDriver.
//
// Ported from the legacy BitmeadowWaylandRouter/DataDevice.swift policy. The
// selection is delivered to a device when set (for the focused client) and when a
// client gains focus through the live seat driver.

@unsafe import Glibc
internal import CompositorServer
import WaylandProtocolTypes
@unsafe import WaylandServer
@unsafe import WaylandServerDispatch

/// The compositor-policy seam for data-device. Focus decides selection delivery;
/// start_drag hands the drag session to the compositor's grab/hit-testing.
@MainActor
protocol DataDeviceDelegate: AnyObject {
    func dataDeviceClientFocused(_ clientKey: WaylandClientID) -> Bool
}

private final class ActiveWaylandDrag {
    weak var source: (any DragSource)?
    /// The source's identity, which outlasts the weak reference in its deinit.
    let sourceIdentity: ObjectIdentifier?
    /// The Wayland client it began in; nil for an X client, whose own grab has
    /// the input.
    let initiatingClientKey: WaylandClientID?
    var targetSurfaceID: UInt32 = 0
    var targetDevices: [WeakReference<WlDataDevice>] = []
    var targetOffers: [WeakReference<WlDataOffer>] = []
    /// The target is an X window.
    var overXWindow = false
    /// The drop was delivered: the receiver reads what it accepted, and the
    /// source waits to hear it finished. The drag no longer grabs input.
    var dropped = false

    init(source: (any DragSource)?, initiatingClientKey: WaylandClientID?) {
        self.source = source
        sourceIdentity = source.map(ObjectIdentifier.init)
        self.initiatingClientKey = initiatingClientKey
    }
}

private final class WeakSelectionObserver {
    weak var observer: (any SelectionObserver)?
    init(_ observer: any SelectionObserver) { self.observer = observer }
}

@MainActor
@safe final class WlDataDeviceManager: ClipboardSelection {
    weak var delegate: (any DataDeviceDelegate)?
    private let compositor: WlCompositor
    fileprivate let hitTester: RouterHitTester
    /// Input routing, attached once input is configured; a drag starts at its
    /// cursor.
    weak var input: InputDispatch?
    fileprivate let dataExchange: DataExchangeService

    private var devices = WeakObjectList<WlDataDevice>()
    private let display: WaylandDisplay
    private var activeDrag: ActiveWaylandDrag?
    /// Whether a drag grabs the pointer and touch: from its start until its
    /// drop or cancellation. A dropped drag whose receiver still reads grabs
    /// nothing, and neither does an X client's.
    var dragActive: Bool {
        activeDrag.map { !$0.dropped && $0.initiatingClientKey != nil } ?? false
    }
    weak var xDropTarget: (any XDropTarget)?
    /// The current clipboard selection source (held weakly — owned by its resource).
    /// Abstracted so an ext-data-control source can become the wl clipboard too.
    private weak var selection: (any SelectionSource)?
    /// Weak references are zeroed before their owner's `deinit`. Preserve only
    /// identity so source teardown can still prove that the dying resource owns
    /// the current selection without retaining it.
    private var selectionIdentity: ObjectIdentifier?
    /// Always-on selection observers (the ext-data-control manager); notified on every
    /// selection change so its clients stay current without focus.
    private var selectionObservers: [WeakSelectionObserver] = []

    /// The current selection source, for an observer's bind-time projection.
    var currentSelection: (any SelectionSource)? { selection }

    init(
        compositor: WlCompositor,
        hitTester: RouterHitTester,
        dataExchange: DataExchangeService,
        display: WaylandDisplay
    ) {
        self.compositor = compositor
        self.hitTester = hitTester
        self.dataExchange = dataExchange
        self.display = display
    }

    func addSelectionObserver(_ observer: any SelectionObserver) {
        selectionObservers.removeAll { $0.observer == nil || $0.observer === observer }
        selectionObservers.append(WeakSelectionObserver(observer))
    }

    fileprivate func addDevice(_ device: WlDataDevice) {
        devices.append(device)
        // A newly-created device for the focused client immediately learns the
        // current selection.
        if delegate?.dataDeviceClientFocused(device.clientKey) == true {
            device.sendSelectionOffer(selection)
        }
    }

    fileprivate func removeDevice(_ device: WlDataDevice) {
        devices.remove(device)
    }

    /// Set the clipboard selection and deliver it to every focused device. Called
    /// from wl_data_device.set_selection and from ext_data_control_device.set_selection.
    func setSelection(_ source: (any SelectionSource)?) {
        // The replaced source's client is told it lost the selection.
        let replacementIdentity = source.map(ObjectIdentifier.init)
        if selectionIdentity != replacementIdentity {
            selection?.selectionCancelled()
        }
        selection = source
        selectionIdentity = replacementIdentity
        for device in devices.liveValues() {
            if delegate?.dataDeviceClientFocused(device.clientKey) == true {
                device.sendSelectionOffer(source)
            }
        }
        // The always-on observers (ext-data-control) re-project regardless of focus.
        selectionObservers.removeAll { $0.observer == nil }
        for box in selectionObservers { box.observer?.clipboardSelectionChanged(source) }
    }

    func selectionSourceDestroyed(_ source: any SelectionSource) {
        guard selectionIdentity == ObjectIdentifier(source) else { return }
        setSelection(nil)
    }

    /// Deliver the current selection to one client's devices on keyboard focus
    /// change.
    func deliverSelection(toClient clientKey: WaylandClientID) {
        for device in devices.liveValues()
        where device.clientKey == clientKey {
            device.sendSelectionOffer(selection)
        }
    }

    fileprivate func startDrag(
        source: WlDataSource?,
        origin: WlSurface,
        icon: WlSurface?,
        serial: UInt32,
        initiatingClientKey: WaylandClientID,
        initialTarget: (
            surfaceID: UInt64, x: Double, y: Double, timeMsec: UInt32
        )?
    ) {
        cancelActiveDrag(notifySource: true)
        activeDrag = ActiveWaylandDrag(source: source, initiatingClientKey: initiatingClientKey)
        if let initialTarget {
            _ = dragMotion(
                surfaceID: initialTarget.surfaceID,
                x: initialTarget.x,
                y: initialTarget.y,
                timeMsec: initialTarget.timeMsec)
        }
        guard let source else { return }
        let sourceHandle = source.exchangeHandle
        let originID = UInt64(origin.objectId)
        let iconID = UInt64(icon?.objectId ?? 0)
        _ = dataExchange.startDrag(
            source: sourceHandle,
            origin: originID,
            icon: iconID,
            target: DataClientHandle(
                rawValue: UInt64(initiatingClientKey.opaqueValue)),
            serial: serial)
    }

    /// Route one drag motion from the authoritative compositor hit test. Returns
    /// true while a DND grab owns pointer/touch motion.
    @discardableResult
    func dragMotion(
        surfaceID: UInt64,
        x: Double,
        y: Double,
        timeMsec: UInt32
    ) -> Bool {
        guard let drag = activeDrag, dragActive else { return false }
        move(drag, surfaceID: surfaceID, x: x, y: y, timeMsec: timeMsec)
        return true
    }

    private func move(
        _ drag: ActiveWaylandDrag, surfaceID: UInt64, x: Double, y: Double, timeMsec: UInt32
    ) {
        let surface =
            surfaceID == 0
            ? nil
            : compositor.surface(id: UInt32(truncatingIfNeeded: surfaceID))
        let targetClientKey = surface?.protocolResource?.clientID
        let permittedSurface: WlSurface?
        if drag.source == nil,
            targetClientKey != drag.initiatingClientKey
        {
            permittedSurface = nil
        } else {
            permittedSurface = surface
        }
        let newID = permittedSurface?.objectId ?? 0
        if drag.targetSurfaceID != newID {
            leaveCurrentTarget(drag)
            if let permittedSurface {
                enterTarget(
                    drag, surface: permittedSurface, x: x, y: y)
            }
        }
        if drag.overXWindow { xDropTarget?.dragMoved(x: x, y: y, timeMsec: timeMsec) }
        for box in drag.targetDevices {
            box.value?.protocolResource.sendMotion(
                time: timeMsec, x: x, y: y)
        }
    }

    /// End the active implicit DND grab when its final pointer/touch contact is
    /// released.
    @discardableResult
    func dropActiveDrag() -> Bool {
        guard let drag = activeDrag, dragActive else { return false }
        drop(drag)
        return true
    }

    private func drop(_ drag: ActiveWaylandDrag) {
        if drag.overXWindow {
            // The X client may yet have to say whether it takes the drop.
            drag.dropped = true
            if let source = drag.source as? WlDataSource {
                _ = dataExchange.dropDrag(source: source.exchangeHandle, acceptedMimeType: nil)
            }
            xDropTarget?.dragDropped()
            return
        }
        let offers = drag.targetOffers.compactMap(\.value)
        let accepted = offers.contains { $0.canDrop }
        guard drag.targetSurfaceID != 0,
            drag.source == nil || accepted
        else {
            cancelActiveDrag(notifySource: true)
            return
        }
        for box in drag.targetDevices {
            box.value?.protocolResource.sendDrop()
        }
        for offer in offers { offer.noteDropped() }
        drag.source?.dragDropped()
        if let source = drag.source as? WlDataSource {
            let handle = source.exchangeHandle
            let mime = offers.compactMap(\.acceptedMimeType).first
            _ = dataExchange.dropDrag(
                source: handle,
                acceptedMimeType: mime)
        }
        if offers.allSatisfy({ $0.version < 3 }) {
            endDrag()
        } else {
            drag.dropped = true
        }
    }

    func cancelActiveDrag(notifySource: Bool) {
        guard let drag = activeDrag else { return }
        // A receiver that was sent the drop is never sent a leave after it.
        if !drag.dropped { leaveCurrentTarget(drag) }
        endDrag()
        if notifySource {
            drag.source?.dragCancelled()
            if let source = drag.source as? WlDataSource {
                let handle = source.exchangeHandle
                dataExchange.cancelDrag(source: handle)
            }
        }
    }

    private func endDrag() {
        guard let drag = activeDrag else { return }
        activeDrag = nil
        if drag.initiatingClientKey != nil { xDropTarget?.dragEnded() }
    }

    fileprivate func sourceDestroyed(_ source: WlDataSource) {
        selectionSourceDestroyed(source)
        if activeDrag?.sourceIdentity == ObjectIdentifier(source) {
            cancelActiveDrag(notifySource: false)
        }
    }

    fileprivate func finishDrag(from offer: WlDataOffer) {
        guard let drag = activeDrag,
            drag.targetOffers.contains(where: { $0.value === offer })
        else { return }
        endDrag()
        drag.source?.dragFinished()
    }

    fileprivate func offerDestroyed(_ offer: WlDataOffer) {
        guard let drag = activeDrag,
            drag.targetOffers.contains(where: { $0.value === offer })
        else { return }
        cancelActiveDrag(notifySource: true)
    }

    private func enterTarget(
        _ drag: ActiveWaylandDrag,
        surface: WlSurface,
        x: Double,
        y: Double
    ) {
        guard let surfaceResource = surface.protocolResource,
            let clientKey = surfaceResource.clientID
        else { return }
        if surface.xwaylandAssociation != nil {
            // An X client learns of a drag as X clients do, never from the X
            // server, which is the Wayland client here.
            guard let source = drag.source,
                let window = hitTester.server.windows.window(bySurfaceObjectId: surface.objectId)
            else { return }
            drag.targetSurfaceID = surface.objectId
            drag.overXWindow = true
            xDropTarget?.dragEntered(windowID: window.id, source: source)
            return
        }
        let targets = devices.liveValues().filter {
            $0.clientKey == clientKey
        }
        drag.targetSurfaceID = surface.objectId
        drag.targetDevices = targets.map(WeakReference.init)
        let serial = display.nextSerial()
        for device in targets {
            let offer = drag.source.flatMap {
                device.makeDragOffer(source: $0, manager: self)
            }
            if let offer {
                drag.targetOffers.append(WeakReference(offer))
            }
            device.protocolResource.sendEnter(
                serial: serial,
                surface: surfaceResource,
                x: x,
                y: y,
                id: offer?.protocolResource)
        }
    }

    private func leaveCurrentTarget(_ drag: ActiveWaylandDrag) {
        guard drag.targetSurfaceID != 0 else { return }
        for box in drag.targetDevices {
            box.value?.protocolResource.sendLeave()
        }
        if drag.overXWindow { xDropTarget?.dragLeft() }
        drag.targetSurfaceID = 0
        drag.overXWindow = false
        drag.targetDevices.removeAll()
        drag.targetOffers.removeAll()
        drag.source?.dragAccepted(nil)
        drag.source?.dragSelected([])
    }
}

extension WlDataDeviceManager: DragExchange {
    func dragSettled(_ source: any DragSource) {
        if activeDrag?.source === source { endDrag() }
    }

    func beginDrag(from source: any DragSource) {
        cancelActiveDrag(notifySource: true)
        activeDrag = ActiveWaylandDrag(source: source, initiatingClientKey: nil)
    }

    func moveDrag(_ source: any DragSource, x: Double, y: Double, timeMsec: UInt32) {
        guard let drag = activeDrag, drag.source === source, !drag.dropped else { return }
        let hit = hitTester.hitTest(sx: x, sy: y)
        let surface = compositor.surface(id: UInt32(truncatingIfNeeded: hit.surfaceId))
        // One X client drops on another without the desktop.
        move(
            drag, surfaceID: surface?.xwaylandAssociation == nil ? hit.surfaceId : 0,
            x: hit.localX, y: hit.localY, timeMsec: timeMsec)
    }

    func dragActionsChanged(_ source: any DragSource) {
        guard let drag = activeDrag, drag.source === source, !drag.dropped else { return }
        for offer in drag.targetOffers { offer.value?.sourceActionsChanged() }
    }

    func takesDrop(of source: any DragSource) -> Bool {
        guard let drag = activeDrag, drag.source === source else { return false }
        return drag.targetOffers.contains {
            $0.value.map { $0.canDrop && $0.acceptedMimeType != nil } ?? false
        }
    }

    func dropDrag(_ source: any DragSource) {
        guard let drag = activeDrag, drag.source === source, !drag.dropped else { return }
        drop(drag)
    }

    func cancelDrag(_ source: any DragSource) {
        if activeDrag?.source === source { cancelActiveDrag(notifySource: true) }
    }
}

extension WlDataDeviceManager: WlDataDeviceManagerRequests {
    // create_data_source(id)
    func createDataSource(
        _ request: WaylandRequest<WlDataDeviceManagerServer>,
        id: WlNewId<WlDataSourceServer>
    ) {
        _ = id.create(
            owner: { handle in
                WlDataSource(
                    resource: handle,
                    manager: self,
                    clientKey: id.clientID)
            },
            installed: { source in
                source.installed()
            })
    }

    // get_data_device(id, seat)
    func getDataDevice(
        _ request: WaylandRequest<WlDataDeviceManagerServer>,
        id: WlNewId<WlDataDeviceServer>,
        seat: WaylandBorrowedObject<WlSeatServer>
    ) {
        guard let binding = seat.owner(as: SeatBinding.self),
            let bindingSeat = binding.seat,
            seat.clientID == id.clientID
        else { return }
        _ = id.create(
            owner: { handle in
                WlDataDevice(
                    resource: handle,
                    manager: self,
                    seat: bindingSeat,
                    clientKey: id.clientID)
            },
            installed: { device in
                self.addDevice(device)
            })
    }
}

/// wl_data_source owner (Rule 9): the offered mime types and the data pipe.
@MainActor
@safe final class WlDataSource {
    private enum Use: Equatable {
        case unused
        case selection
        case drag
    }

    private weak var manager: WlDataDeviceManager?
    // Weak: an `isolated deinit` released off the main actor runs later, as a
    // queued job, possibly after the object it reports to has been freed. Every
    // reference a deinit reads must survive that.
    private weak var dataExchange: DataExchangeService?
    let exchangeHandle: DataSourceHandle
    private(set) var mimes: [String] = []
    private(set) var actions: UInt32 = 0
    private let resourceHandle: WaylandResourceHandle<WlDataSourceServer>
    private var use: Use = .unused
    private var actionsSet = false

    init(
        resource: WaylandResourceHandle<WlDataSourceServer>,
        manager: WlDataDeviceManager,
        clientKey: WaylandClientID
    ) {
        self.resourceHandle = resource
        self.manager = manager
        let dataExchange = manager.dataExchange
        self.dataExchange = dataExchange
        let handle = DataSourceHandle(rawValue: dataExchange.allocateHandle())
        dataExchange.sourceCreated(
            handle,
            ownerKind: .wayland,
            client: DataClientHandle(
                rawValue: UInt64(clientKey.opaqueValue)))
        exchangeHandle = handle
    }

    fileprivate func installed() {
        let handle = exchangeHandle
        let resourceHandle = self.resourceHandle
        dataExchange?.registerSourceEvents(
            handle,
            onSend: { mime, fd in
                guard resourceHandle.isLive else {
                    if fd >= 0 { close(fd) }
                    return
                }
                resourceHandle.sendSend(mime_type: mime, fd: fd)
                if fd >= 0 { close(fd) }
            },
            onCancel: {
                resourceHandle.sendCancelled()
            })
    }

    /// Relay a receiving client's fd to this source as a `send` event; the source
    /// client writes the data and closes the fd. The server owns the relayed fd.
    fileprivate func send(mime: String, fd: Int32) {
        guard resourceHandle.isLive else {
            if fd >= 0 { close(fd) }
            return
        }
        resourceHandle.sendSend(mime_type: mime, fd: fd)
        if fd >= 0 { close(fd) }
    }

    isolated deinit {
        manager?.sourceDestroyed(self)
        let handle = exchangeHandle
        _ = dataExchange?.sourceDestroyed(handle)
    }

    /// Whether it is or once was the selection.
    fileprivate var wasSelection: Bool { use == .selection }

    fileprivate func claimForSelection() -> Bool {
        guard use == .unused, !actionsSet else { return false }
        use = .selection
        return true
    }

    fileprivate func claimForDrag() -> Bool {
        guard use == .unused else { return false }
        use = .drag
        return true
    }

}

extension WlDataSource: DragSource {
    var dragActions: DragActions {
        actionsSet ? DragActions(rawValue: actions) : .copy
    }

    func dragAccepted(_ mimeType: String?) {
        resourceHandle.sendTarget(mime_type: mimeType)
    }

    func dragSelected(_ action: DragActions) {
        guard resourceHandle.supportsAction else { return }
        resourceHandle.sendAction(
            dnd_action: WlDataDeviceManagerDndAction(rawValue: action.rawValue))
    }

    func dragDropped() {
        guard resourceHandle.supportsDndDropPerformed else { return }
        resourceHandle.sendDndDropPerformed()
    }

    func dragFinished() {
        guard resourceHandle.supportsDndFinished else { return }
        resourceHandle.sendDndFinished()
    }

    func dragCancelled() {
        resourceHandle.sendCancelled()
    }
}

extension WlDataSource: WlDataSourceRequests {
    func offer(_ request: WaylandRequest<WlDataSourceServer>, mime_type: String) {
        mimes.append(mime_type)
        dataExchange?.addMimeType(mime_type, to: exchangeHandle)
    }

    func setActions(
        _ request: WaylandRequest<WlDataSourceServer>, dnd_actions: WlDataDeviceManagerDndAction
    ) {
        guard dnd_actions.rawValue & ~DndActionNegotiation.allowedMask == 0 else {
            request.postError(
                .invalidActionMask, message: "drag action mask contains unsupported bits")
            return
        }
        guard !actionsSet, use == .unused else {
            request.postError(
                .invalidSource, message: "drag actions can be set once before the source is used")
            return
        }
        actionsSet = true
        actions = dnd_actions.rawValue
    }
}

extension WlDataSource: SelectionSource {
    var selectionMimeTypes: [String] { mimes }
    func sendSelection(mime: String, fd: Int32) { send(mime: mime, fd: fd) }
    /// wl_data_source.cancelled: this source is no longer the selection.
    func selectionCancelled() {
        resourceHandle.sendCancelled()
    }
}

/// wl_data_offer owner (Rule 9): introduces a source's mimes to a receiving client
/// and pipes its `receive` fd back to the source (which may be a wl_data_source or an
/// ext-data-control source — the shared SelectionSource).
@MainActor
@safe final class WlDataOffer {
    enum Kind: Equatable {
        case selection
        case drag
    }

    private weak var manager: WlDataDeviceManager?
    private weak var source: (any SelectionSource)?
    private weak var dragSource: (any DragSource)?
    private let kind: Kind
    private let resourceHandle: WaylandResourceHandle<WlDataOfferServer>
    fileprivate var protocolResource: WaylandResourceHandle<WlDataOfferServer> { resourceHandle }
    private(set) var version: Int32
    fileprivate var acceptedMimeType: String?
    private var selectedAction: UInt32 = 0
    /// What the receiver does with a drop, once it has said.
    private var destination: (actions: UInt32, preferred: UInt32)?
    private var dropped = false
    private var finished = false

    init(
        resource: WaylandResourceHandle<WlDataOfferServer>,
        source: (any SelectionSource)?
    ) {
        resourceHandle = resource
        version = resource.version ?? 1
        self.source = source
        kind = .selection
    }

    init(
        resource: WaylandResourceHandle<WlDataOfferServer>,
        source: any DragSource,
        manager: WlDataDeviceManager
    ) {
        resourceHandle = resource
        version = resource.version ?? 1
        self.source = source
        dragSource = source
        self.manager = manager
        kind = .drag
    }

    isolated deinit {
        manager?.offerDestroyed(self)
    }

    var canDrop: Bool {
        kind == .drag
            && (version < 3
                || acceptedMimeType != nil && selectedAction != 0)
    }

    func noteDropped() { dropped = true }

    /// Choose what a drop does from what both sides let it do.
    private func negotiate(_ destination: (actions: UInt32, preferred: UInt32)) throws {
        guard let dragSource else { return }
        let result = try DndActionNegotiation.resolve(
            sourceActions: dragSource.dragActions.rawValue,
            destinationActions: destination.actions,
            preferredAction: destination.preferred)
        self.destination = destination
        guard result.selectedAction != selectedAction else { return }
        selectedAction = result.selectedAction
        dragSource.dragSelected(DragActions(rawValue: selectedAction))
        resourceHandle.sendAction(
            dnd_action: WlDataDeviceManagerDndAction(rawValue: selectedAction))
    }

    fileprivate func sendSourceActions() {
        guard let dragSource, resourceHandle.supportsSourceActions else { return }
        resourceHandle.sendSourceActions(
            source_actions: WlDataDeviceManagerDndAction(rawValue: dragSource.dragActions.rawValue))
    }

    fileprivate func sourceActionsChanged() {
        sendSourceActions()
        if let destination { try? negotiate(destination) }
    }
}

extension WlDataOffer: WlDataOfferRequests {
    func accept(
        _ request: WaylandRequest<WlDataOfferServer>, serial: UInt32,
        mime_type: String?
    ) {
        guard !finished else {
            request.postError(.invalidOffer, message: "offer is already finished")
            return
        }
        guard kind == .drag, let dragSource else { return }
        acceptedMimeType = mime_type.flatMap {
            dragSource.selectionMimeTypes.contains($0) ? $0 : nil
        }
        dragSource.dragAccepted(acceptedMimeType)
    }

    // receive(mime, fd): relay to the source's send event (the data transfer).
    func receive(
        _ request: WaylandRequest<WlDataOfferServer>, mime_type: String,
        fd: consuming WaylandOwnedFileDescriptor
    ) {
        guard !finished else {
            request.postError(.invalidOffer, message: "offer is already finished")
            return
        }
        guard let source else { return }
        source.sendSelection(mime: mime_type, fd: fd.take())
    }

    func finish(_ request: WaylandRequest<WlDataOfferServer>) {
        guard kind == .drag, dropped,
            acceptedMimeType != nil,
            selectedAction == 1 || selectedAction == 2,
            !finished
        else {
            request.postError(
                .invalidFinish, message: "drag offer cannot be finished in its current state")
            return
        }
        finished = true
        manager?.finishDrag(from: self)
    }

    func setActions(
        _ request: WaylandRequest<WlDataOfferServer>, dnd_actions: WlDataDeviceManagerDndAction,
        preferred_action: WlDataDeviceManagerDndAction
    ) {
        guard kind == .drag, dragSource != nil, !finished else {
            request.postError(.invalidOffer, message: "actions are valid only on a live drag offer")
            return
        }
        do {
            try negotiate((dnd_actions.rawValue, preferred_action.rawValue))
        } catch DndActionNegotiation.ValidationError.invalidMask {
            request.postError(
                .invalidActionMask, message: "destination action mask contains unsupported bits")
        } catch {
            request.postError(
                .invalidAction,
                message: "preferred action must be one advertised destination action")
        }
    }
}

/// wl_data_device owner (Rule 9): the per-seat clipboard/DnD endpoint for a client.
@MainActor
@safe final class WlDataDevice {
    private weak var manager: WlDataDeviceManager?
    private weak var seat: WlSeat?
    let clientKey: WaylandClientID
    private let resourceHandle: WaylandResourceHandle<WlDataDeviceServer>
    fileprivate var protocolResource: WaylandResourceHandle<WlDataDeviceServer> { resourceHandle }

    init(
        resource: WaylandResourceHandle<WlDataDeviceServer>,
        manager: WlDataDeviceManager,
        seat: WlSeat,
        clientKey: WaylandClientID
    ) {
        self.resourceHandle = resource
        self.manager = manager
        self.seat = seat
        self.clientKey = clientKey
    }
    /// Emit data_offer + offer(mime)* + selection(offer) for `source`, or
    /// selection(null) to clear.
    fileprivate func sendSelectionOffer(_ source: (any SelectionSource)?) {
        guard let source else {
            resourceHandle.sendSelection(id: nil)
            return
        }
        _ = resourceHandle.createDataOffer(
            owner: { handle in
                WlDataOffer(resource: handle, source: source)
            },
            installed: { offer in
                for mime in source.selectionMimeTypes {
                    offer.protocolResource.sendOffer(mime_type: mime)
                }
                resourceHandle.sendSelection(id: offer.protocolResource)
            })
    }

    fileprivate func makeDragOffer(
        source: any DragSource,
        manager: WlDataDeviceManager
    ) -> WlDataOffer? {
        resourceHandle.createDataOffer(
            owner: { handle in
                WlDataOffer(
                    resource: handle, source: source, manager: manager)
            },
            installed: { offer in
                for mime in source.selectionMimeTypes {
                    offer.protocolResource.sendOffer(mime_type: mime)
                }
                offer.sendSourceActions()
            })
    }

    isolated deinit { manager?.removeDevice(self) }
}

extension WlDataDevice: WlDataDeviceRequests {
    // start_drag(source, origin, icon, serial)
    func startDrag(
        _ request: WaylandRequest<WlDataDeviceServer>,
        source sourceRes: WaylandBorrowedObject<WlDataSourceServer>?,
        origin originRes: WaylandBorrowedObject<WlSurfaceServer>,
        icon iconRes: WaylandBorrowedObject<WlSurfaceServer>?, serial: UInt32
    ) {
        let source = sourceRes?.owner(as: WlDataSource.self)
        let origin = originRes.owner(as: WlSurface.self)
        let icon = iconRes?.owner(as: WlSurface.self)
        guard let origin,
            seat?.authorize(
                serial: serial,
                clientKey: clientKey,
                surfaceID: origin.objectId,
                kinds: [.pointerButton, .touchDown]) == true
        else { return }
        if let source, !source.claimForDrag() {
            request.postError(.usedSource, message: "data source was already used")
            return
        }
        if let icon, !icon.claimDragIconRole() {
            request.postError(.role, message: "drag icon surface already has an incompatible role")
            return
        }
        guard let manager else { return }
        let initialTarget = manager.input.map { input in
            let snapshot = input.currentSnapshot()
            let hit = manager.hitTester.hitTest(
                sx: snapshot.cursorX,
                sy: snapshot.cursorY)
            return (
                UInt64(hit.surfaceId),
                hit.localX,
                hit.localY,
                UInt32(
                    truncatingIfNeeded:
                        InputDispatch.monotonicNowNs() / 1_000_000)
            )
        }
        manager.startDrag(
            source: source,
            origin: origin,
            icon: icon,
            serial: serial,
            initiatingClientKey: clientKey,
            initialTarget: initialTarget)
    }

    // set_selection(source, serial)
    func setSelection(
        _ request: WaylandRequest<WlDataDeviceServer>,
        source sourceRes: WaylandBorrowedObject<WlDataSourceServer>?, serial: UInt32
    ) {
        let source = sourceRes?.owner(as: WlDataSource.self)
        // The seat's attention is on the client: it holds keyboard focus, or
        // it quotes a button, touch or pen the user gave it. A focused client's
        // serial is not consulted: applications copy long after the key that
        // asked for it, and some quote a serial that names no input at all.
        guard
            manager?.delegate?.dataDeviceClientFocused(clientKey) == true
                || seat?.authorize(
                    serial: serial,
                    clientKey: clientKey,
                    kinds: [.pointerButton, .touchDown, .penTip],
                    held: false) == true
        else { return }
        if let source, source.wasSelection {
            // GTK 3 sets a copy's source again once it has offered another
            // type, so the selection's types are announced anew. A source
            // replaced meanwhile stays replaced: its client is being told.
            guard manager?.currentSelection === source else { return }
        } else if let source, !source.claimForSelection() {
            request.postError(.usedSource, message: "data source was already used")
            return
        }
        manager?.setSelection(source)
    }
}
