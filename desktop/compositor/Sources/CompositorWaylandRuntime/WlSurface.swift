internal import BitmeadowRendering
// wl_surface on the router — the compositor's content-update transaction model
// (boundary plan line 207: "Preserve pending/committed wl_surface transaction
// semantics in Swift. Libwayland owns message/resource mechanics, not compositor
// content-update policy.").
//
// Protocol requests accumulate into double-buffered `pending` state; commit
// latches pending → current atomically, manages wl_buffer release, and snapshots
// the update to the scene delegate. Frame callbacks accumulated across commits
// complete on the next presentation tick.
//
// The scene delegate is the seam to the live retained scene author. It receives
// immutable commits and drives surface attach, content, layout, and damage.

import CompositorServerTypes
import RenderModel
import BitmeadowGraphics
import BitmeadowWindowing
import WaylandProtocolTypes
import WaylandServer
import Tracy
import WaylandServerDispatch

@MainActor
@safe final class WlSurface: WaylandResourceOwnerLifetime {
    // Weak: a surface must not keep its compositor alive (Rule 9 — a surface is
    // owned only by its resource). This is also nil-safe at teardown, where the
    // display (and thus surface-resource destruction) outlives the compositor.
    weak let compositor: WlCompositor?
    private weak var pointerCursorSurface: PointerCursorSurface?
    let version: Int32
    /// Process-unique compositor identity. Wayland object ids are scoped to one
    /// client and routinely collide across clients, so they cannot key focus,
    /// scene, input, or drag state.
    let id: WlSurfaceID
    /// The wl_surface resource. Set right after creation; nil after destruction.
    private let resourceHandle: WaylandResourceHandle<WlSurfaceServer>?
    var protocolResource: WaylandResourceHandle<WlSurfaceServer>? {
        resourceHandle
    }

    private var pending = SurfacePendingState()
    private var current = SurfaceCurrentState()
    private(set) var currentShmSnapshot: WaylandShmSnapshot?
    private var shmHistory: (mapping: SurfaceShmMapping, update: WaylandShmUpdate)?
    /// Content updates committed before they were ready, oldest first. Each
    /// applies once its `wp_fifo_v1` barrier clears and its
    /// `wp_commit_timer_v1` timestamp comes, and none overtakes another.
    private(set) var contentQueue: [SurfaceTransaction] = []
    /// When the surface's `wp_fifo_v1` barrier was set; nil while it is
    /// clear.
    var fifoBarrierSetNs: UInt64?
    /// Whether a `wp_fifo_v1` and a `wp_commit_timer_v1` set constraints
    /// this surface's pending state carries.
    var pendingConstraints: ContentUpdateConstraints {
        get { pending.constraints }
        set { pending.constraints = newValue }
    }

    /// The committed buffer. It keeps the contents the surface shows after
    /// the client destroys the wl_buffer object, which then ends `isLive`.
    private(set) var currentBuffer: WaylandResourceReference<WlBufferServer>? {
        get { current.buffer }
        set { current.buffer = newValue }
    }
    /// Whether the surface has content.
    var hasCurrentBuffer: Bool { currentBuffer != nil }

    /// The kind of pixels the buffer of the client's newest commit holds,
    /// which may still wait to apply; nil without one.
    private(set) var committedPixels: PixelKind?
    enum PixelKind { case rgb, ycbcr }

    private(set) var bufferScale: Int32 {
        get { current.bufferScale }
        set { current.bufferScale = newValue }
    }
    private(set) var bufferTransform: BufferTransform {
        get { current.bufferTransform }
        set { current.bufferTransform = newValue }
    }
    private(set) var opaqueRegion: RegionSnapshot? {
        get { current.opaqueRegion }
        set { current.opaqueRegion = newValue }
    }
    private(set) var inputRegion: RegionSnapshot? {
        get { current.inputRegion }
        set { current.inputRegion = newValue }
    }
    private(set) var offsetX: Int32 {
        get { current.offsetX }
        set { current.offsetX = newValue }
    }
    private(set) var offsetY: Int32 {
        get { current.offsetY }
        set { current.offsetY = newValue }
    }
    private(set) var committed: Bool {
        get { current.committed }
        set { current.committed = newValue }
    }

    /// This surface's committed content extent in surface-local logical pixels
    /// (buffer size / buffer scale). Published each commit by the router window
    /// driver; the router hit-test uses it as the surface's default input bounds
    /// when no `wl_surface.set_input_region` is present. 0 until first content.
    var committedLogicalWidth: Double {
        get { current.logicalWidth }
        set { current.logicalWidth = newValue }
    }
    var committedLogicalHeight: Double {
        get { current.logicalHeight }
        set { current.logicalHeight = newValue }
    }

    // MARK: render-state
    //
    // The surface owns its render *resource* identity: the client surface id the
    // server made for its content, which it holds across commits, and 0 while it
    // shows none. The scene driver sends each commit's content to the renderer
    // under that id and publishes it as the surface's backing-layer content
    // through the scene feeder — the author owns the surface→layer mapping, so
    // the surface holds no layer ids.
    // Released through `CompositorRenderService` when the surface tears down.
    var renderClientSurfaceID: UInt32 {
        get { current.renderClientSurfaceID }
        set {
            let oldValue = current.renderClientSurfaceID
            guard oldValue != newValue else { return }
            current.renderClientSurfaceID = newValue
            // Another texture holds none of the images uploaded so far, and
            // no GPU shows an image carried to it.
            contentUploads.removeAll()
            carriage = nil
            compositor?.surfaceRenderIdentityChanged(
                self, from: oldValue)
        }
    }
    /// Revision of the pixels stored under the stable client surface id. The id is
    /// intentionally reused across commits, so scene content must carry this
    /// changing value or the retained renderer will treat a new client buffer as
    /// unchanged and withhold both redraw and the next frame callback.
    private(set) var renderContentGeneration: UInt64 {
        get { current.renderContentGeneration }
        set { current.renderContentGeneration = newValue }
    }
    private var committedBufferGeneration: UInt64 {
        get { current.bufferGeneration }
        set { current.bufferGeneration = newValue }
    }

    /// The renderer shows an imported buffer, so its texture holds none of
    /// the images uploaded before.
    func didImportContent(generation: UInt64) {
        renderContentGeneration = generation
        contentUploads.removeAll()
    }

    /// A commit's damage never reached the scene, so the next image may differ
    /// from the shown one anywhere.
    private var damageWasLost = false

    /// The uploads handed to the renderer, oldest first, each with the
    /// attachment whose image it carried. Three cover the two attachments an
    /// update can name rows against.
    private var contentUploads:
        [(image: WaylandShmUpdate.Generation, receipt: ClientUploadReceipt)] = []
    /// What the surface's GPUs show of its dmabuf content: nil while it shows
    /// none, or an upload every GPU holds.
    var carriage: SurfaceCarriage?

    /// The renderer took an upload of `image`, the attachment's identity, or
    /// of an image with no history when nil.
    func didUploadContent(
        generation: UInt64, image: WaylandShmUpdate.Generation?, receipt: ClientUploadReceipt
    ) {
        renderContentGeneration = generation
        guard let image else {
            contentUploads.removeAll()
            return
        }
        contentUploads.append((image, receipt))
        if contentUploads.count > 3 { contentUploads.removeFirst() }
    }

    /// The attachment whose image the renderer's texture holds at least as
    /// new as, or nil when that is unknown: the base the next upload names
    /// its changed rows against. An upload still pending may never reach
    /// the texture, so the base is the newest accepted one before it.
    var uploadedImage: WaylandShmUpdate.Generation? {
        for upload in contentUploads.reversed() {
            switch upload.receipt.state {
            case .accepted: return upload.image
            case .refused: return nil
            case .pending: continue
            }
        }
        return nil
    }

    /// Complete the release contract for committed content that has no outstanding
    /// GPU or KMS ownership: copied SHM pixels or a rejected import. Keep the
    /// committed protocol state intact until the client replaces/detaches it, while
    /// recording that its release transition has already occurred.
    func releaseCurrentBufferImmediately() {
        current.bufferUse?.finish()
        current.bufferUse = nil
    }

    /// The client can overwrite the storage as soon as it sees release.
    /// Rebinding a cursor changes the hotspot without attaching new pixels.
    func committedCursorImage() -> (pixels: [UInt8], width: UInt32, height: UInt32)? {
        if let image = current.cursorImage { return image }
        if let snapshot = currentShmSnapshot {
            current.cursorImage = PointerCursorSurface.cursorImage(from: snapshot)
        }
        guard let image = current.cursorImage else { return nil }
        releaseCurrentBufferImmediately()
        return image
    }

    /// How the surface shows a buffer of `pixels`.
    func mapping(ofBuffer pixels: BufferPixelSize) -> SurfaceBufferMapping {
        SurfaceBufferMapping(
            pixels: pixels, scale: bufferScale, transform: bufferTransform,
            viewportSource: aux.viewportSource, clientScale: clientScale)
    }

    /// How the surface shows the buffer it last committed.
    var bufferMapping: SurfaceBufferMapping { mapping(ofBuffer: committedBufferPixelSize()) }

    /// How many of its client's own units make one point: more than one for
    /// the X server, which counts in X pixels. Its client's regions, damage
    /// and pointer positions are in those units.
    var clientScale: Double {
        compositor?.xwayland.scale(for: protocolResource?.clientID) ?? 1
    }

    /// A size in points as the whole number of its client's units it stands for.
    func clientUnits(width: Double, height: Double) -> (width: UInt32, height: UInt32) {
        let scale = clientScale
        return (
            UInt32(max(1, (width * scale).rounded())), UInt32(max(1, (height * scale).rounded()))
        )
    }

    /// Whether the client declared `width` by `height` points of the surface
    /// opaque.
    func isDeclaredOpaque(width: Double, height: Double) -> Bool {
        guard let opaqueRegion, width > 0, height > 0 else { return false }
        let scale = clientScale
        // A size that came from whole units is whole again but for rounding.
        func covering(_ points: Double) -> Int32 {
            Int32(max(1, (points * scale - 1e-6).rounded(.up)))
        }
        return opaqueRegion.region.contains(
            RegionRect(x: 0, y: 0, width: covering(width), height: covering(height)))
    }

    /// The surface's own size when it shows a buffer of `pixels`.
    func logicalSize(ofBuffer pixels: BufferPixelSize) -> SurfaceLogicalSize {
        mapping(ofBuffer: pixels).logicalSize(destination: aux.viewportDestination)
    }

    private func retireCurrentBuffer() {
        current.cursorImage = nil
        currentShmSnapshot = nil
        releaseCurrentBufferImmediately()
    }

    /// Move the commit's release authority into the exact DMA-BUF import.
    /// Detach or destruction can no longer release the attachment early.
    func takeBufferUse() -> SurfaceBufferUse? {
        defer { current.bufferUse = nil }
        return current.bufferUse
    }

    // MARK: surface-adjacent protocol state
    //
    // Double-buffered with content: requests write the pending* fields, which
    // latch into `aux` on commit. Protocol objects own only their resource
    // lifecycle; this surface owns the state.
    weak var viewport: WpViewport?
    /// The surface-adjacent state latched at the last commit.
    private(set) var aux = SurfaceAuxState()
    /// What its client wants blurred behind it, if anything. A client may ask
    /// before its window maps, and a window that unmaps loses its scene, so the
    /// surface keeps it for the next one.
    var blur: SurfaceBlur?
    /// At most one object of each surface-adjacent kind may attach to a surface;
    /// the factories raise the protocol's "<x>_exists" error otherwise.
    private var claimedAux: Set<SurfaceAuxKind> = []

    /// Double-buffered protocol objects notified when this surface's content
    /// commit applies (held weakly; dead boxes are compacted on iteration).
    private var commitObservers: [WeakCommitObserver] = []
    /// What the next content commit does as it applies, by the kind of object
    /// that asked. It outlives the object, whose destruction can ask for one.
    private var pendingEffects: [SurfaceAuxKind: () -> Void] = [:]

    // MARK: fractional scale (wp_fractional_scale_v1) — output-affinity advice
    //
    // Not buffered: the preferred scale tracks output membership and is pushed to
    // the bound object whenever it changes. Held weakly (Rule 9).
    weak var fractionalScaleSink: (any PreferredScaleSink)?
    /// The color feedback objects that follow this surface's preferred
    /// image description.
    private var colorFeedbacks = WeakObjectList<WpColorManagementSurfaceFeedback>()
    /// Preferred fractional scale ×120 (120 = 1.0). Recomputed from the surface's
    /// entered-output set in `refreshPreferredScale`; defaults to 1.0.
    private(set) var preferredFractionalScale120: UInt32 = 120

    // MARK: output membership (wl_surface.enter / leave)
    //
    // The set of outputs this surface currently overlaps, in DisplayID space. The
    // presentation walk recomputes overlap each frame and pushes the set through a
    // router crossing; `updateEnteredOutputs` diffs it to emit enter/leave and to
    // drive the preferred buffer and fractional scale.
    private var enteredOutputs: Set<UInt64> = []
    /// The last preferred buffer scale advertised (v6+); `bind` sends the default.
    private var sentPreferredBufferScale: Int32 = 1

    /// True once the presentation walk has reported this surface's output set, so
    /// per-output routing (present/feedback/tearing) can prefer precise membership
    /// over the conservative role/window fallback.
    var hasKnownOutputMembership: Bool { !enteredOutputs.isEmpty }
    /// Whether this surface currently overlaps `outputID` (per the last reported set).
    func overlapsOutput(_ outputID: UInt64) -> Bool { enteredOutputs.contains(outputID) }
    var enteredOutputIDs: Set<UInt64> { enteredOutputs }

    let presentation = SurfacePresentationState()
    private(set) var earliestPresentationNs: UInt64?
    private var nextCommitID: UInt64 = 1
    var currentCommitID: UInt64 { presentation.currentCommitID }
    var completedFrameCallbacks: Int {
        presentation.completedFrameCallbacks
    }

    let subsurfaceTopology = SubsurfaceTopology()

    private var popupList = WeakObjectList<XdgPopup>()
    private var inputPopupList = WeakObjectList<InputPopupSurfaceV2>()
    /// The popups over this surface, back to front: the application's own in
    /// the order they opened, then the input method's.
    var popups: [any SurfacePopup] { popupList.liveValues() + inputPopupList.liveValues() }

    func addPopup(_ popup: XdgPopup) { popupList.append(popup) }
    func removePopup(_ popup: XdgPopup) { popupList.remove(popup) }
    func addPopup(_ popup: InputPopupSurfaceV2) { inputPopupList.append(popup) }
    func removePopup(_ popup: InputPopupSurfaceV2) { inputPopupList.remove(popup) }

    var objectId: UInt32 { id.rawValue }

    /// The client-scoped protocol object id. Use only for wire diagnostics;
    /// compositor state must use `objectId`.
    var wireObjectId: UInt32 {
        resourceHandle?.objectID ?? 0
    }

    // MARK: role (xdg_surface / layer surface)
    //
    // A surface has one role object at a time, and the kind of role it first
    // takes is its kind for life. Once the object is destroyed the surface may
    // take that kind again: Chrome hides a window and shows it again this way.
    // The role's protocol resource owns the object.
    private(set) weak var role: (any WlSurfaceRole)?
    var xwaylandAssociation: XwaylandAssociation?
    private(set) var roleIdentity: SurfaceRoleIdentity?

    /// Whether the surface can take a role of `identity` now: it has no role
    /// object, and never had a role of another kind.
    func canTakeRole(_ identity: SurfaceRoleIdentity) -> Bool {
        role == nil && (roleIdentity == nil || roleIdentity == identity)
    }

    /// Give the surface `role`, of kind `identity`. The caller asked
    /// `canTakeRole` before it created the object.
    func takeRole(_ identity: SurfaceRoleIdentity, _ role: any WlSurfaceRole) {
        precondition(canTakeRole(identity))
        roleIdentity = identity
        self.role = role
    }

    /// `role`'s object is destroyed. The surface keeps its kind.
    func releaseRole(_ role: any WlSurfaceRole) {
        if self.role === role { self.role = nil }
    }

    func claimSubsurfaceRole() -> Bool {
        guard roleIdentity == nil else { return false }
        roleIdentity = .subsurface
        return true
    }

    /// `wl_pointer.set_cursor` gives a surface the permanent cursor role. Reusing
    /// the same surface as a cursor is valid; assigning any other role is not.
    func claimCursorRole() -> Bool {
        if roleIdentity == .cursor { return true }
        guard roleIdentity == nil else { return false }
        roleIdentity = .cursor
        return true
    }

    func claimDragIconRole() -> Bool {
        if roleIdentity == .dragIcon { return true }
        guard roleIdentity == nil else { return false }
        roleIdentity = .dragIcon
        return true
    }

    func releaseSubsurfaceRole() {
        guard roleIdentity == .subsurface else { return }
        roleIdentity = nil
    }

    /// Whether a buffer is attached or committed, which is what a shell role
    /// refuses to be constructed on. A commit that carried no buffer leaves
    /// the surface constructible: SDL attaches nothing and commits before it
    /// asks for an xdg_surface.
    var hasBufferAttachedOrCommitted: Bool { hasCurrentBuffer || pending.buffer != nil }

    /// Whether an xdg_surface can be made for the surface, as a toplevel or a
    /// popup: which one is not known until its role object is.
    var canTakeXdgSurface: Bool {
        canTakeRole(.xdgToplevel) || canTakeRole(.xdgPopup)
    }

    /// The surface has an xdg_surface, which has no role object yet.
    func takeXdgSurface(_ xdgSurface: XdgSurface) {
        precondition(canTakeXdgSurface)
        role = xdgSurface
    }

    /// The surface's xdg_surface becomes a toplevel or a popup. Returns false
    /// for a surface that was the other.
    func identifyXdgSurface(_ xdgSurface: XdgSurface, as identity: SurfaceRoleIdentity) -> Bool {
        guard role === xdgSurface, roleIdentity == nil || roleIdentity == identity
        else { return false }
        roleIdentity = identity
        return true
    }

    init(
        resource: WaylandResourceHandle<WlSurfaceServer>,
        compositor: WlCompositor,
        pointerCursorSurface: PointerCursorSurface,
        version: Int32,
        stableObjectId: UInt32
    ) {
        self.resourceHandle = resource
        self.compositor = compositor
        self.pointerCursorSurface = pointerCursorSurface
        self.version = version
        self.id = WlSurfaceID(stableObjectId)
    }

    /// State-machine fixture initializer. Wire-created surfaces always use the
    /// typed-handle initializer above.
    init(
        compositor: WlCompositor,
        pointerCursorSurface: PointerCursorSurface,
        version: Int32,
        stableObjectId: UInt32
    ) {
        resourceHandle = nil
        self.compositor = compositor
        self.pointerCursorSurface = pointerCursorSurface
        self.version = version
        self.id = WlSurfaceID(stableObjectId)
    }

    func sendInitialPreferredScale() {
        // Seed the v6 preferred scale before the surface enters an output. The
        // entered-output set recomputes and republishes the live per-output value.
        if let resourceHandle, resourceHandle.supportsPreferredBufferScale {
            resourceHandle.sendPreferredBufferScale(
                factor: compositor?.preferredBufferScale ?? 1)
        }
    }

    // MARK: Request application

    func attach(
        buffer: WaylandResourceReference<WlBufferServer>?,
        x: Int32,
        y: Int32
    ) {
        pending.bufferAttached = true
        pending.buffer = buffer
        // attach x/y is superseded by the offset request in v5+; record either way.
        pending.offsetX = x
        pending.offsetY = y
    }

    func addSurfaceDamage(_ r: WlRect) {
        SurfaceDamage.append(r, to: &pending.surfaceDamage)
    }

    func addBufferDamage(_ r: WlRect) {
        SurfaceDamage.append(r, to: &pending.bufferDamage)
    }

    func addFrameCallback(
        _ callback: WaylandResourceReference<WlCallbackServer>
    ) {
        pending.frameCallbacks.append(callback)
    }

    func addPresentationFeedback(
        _ feedback:
            WaylandResourceReference<WpPresentationFeedbackServer>
    ) {
        pending.presentationFeedbacks.append(feedback)
    }

    func setOpaqueRegion(_ snapshot: RegionSnapshot?) { pending.opaque = .set(snapshot) }
    func setInputRegion(_ snapshot: RegionSnapshot?) { pending.input = .set(snapshot) }
    func setBufferScale(_ scale: Int32) { pending.bufferScale = scale }
    func setBufferTransform(_ transform: BufferTransform) { pending.bufferTransform = transform }
    func setOffset(x: Int32, y: Int32) {
        pending.offsetX = x
        pending.offsetY = y
    }

    var missingReleaseBuffer: Bool {
        !pending.releaseCallbacks.isEmpty && pending.buffer == nil
    }

    func installPendingReleaseCallback(_ callback: WlNewId<WlCallbackServer>) {
        if let resource = callback.createBare() { pending.releaseCallbacks.append(resource) }
    }

    // MARK: surface-adjacent protocol setters (write pending; latched on commit)

    func setPendingViewportSource(_ rect: WlFRect?) {
        pending.viewportSource = rect
        pending.viewportSourceSet = true
    }
    func setPendingViewportDestination(_ size: WlSize?) {
        pending.viewportDestination = size
        pending.viewportDestinationSet = true
    }
    // MARK: one-per-surface aux claims

    func hasAux(_ kind: SurfaceAuxKind) -> Bool { claimedAux.contains(kind) }
    /// Claim a surface-adjacent slot; false if already taken (caller posts the error).
    @discardableResult func claimAux(_ kind: SurfaceAuxKind) -> Bool {
        guard !claimedAux.contains(kind) else { return false }
        claimedAux.insert(kind)
        return true
    }
    func releaseAux(_ kind: SurfaceAuxKind) { claimedAux.remove(kind) }

    /// Run `effect` as the next content commit applies, in place of what `kind`
    /// had asked of it before.
    func setPendingEffect(_ kind: SurfaceAuxKind, _ effect: @escaping () -> Void) {
        pendingEffects[kind] = effect
    }

    /// Register a double-buffered protocol object to latch on this surface's commit.
    func addCommitObserver(_ observer: any WlSurfaceCommitObserver) {
        commitObservers.append(WeakCommitObserver(observer))
    }

    func removeCommitObserver(_ observer: any WlSurfaceCommitObserver) {
        commitObservers.removeAll {
            $0.observer == nil || $0.observer === observer
        }
    }

    func registerColorFeedback(_ feedback: WpColorManagementSurfaceFeedback) {
        colorFeedbacks.append(feedback)
    }

    /// The image description this surface prefers: that of the output it is
    /// on with the largest scale, the lowest id among equals, which is the
    /// output whose pixels it is drawn for. An output's ICC description
    /// unless `parametric`. Before it is on any output, the first output's.
    func preferredColorDescription(parametric: Bool) -> ImageDescriptionRecord {
        guard let compositor else { return .sRGBOutput }
        let entered = enteredOutputs.compactMap { compositor.output(id: $0) }
        let output =
            entered.min {
                ($0.state.fractionalScale, $1.outputId) > ($1.state.fractionalScale, $0.outputId)
            } ?? compositor.outputs.first
        return output?.colorDescription(parametric: parametric) ?? .sRGBOutput
    }

    /// Update the preferred fractional scale (×120) and push it to a bound
    /// wp_fractional_scale_v1, if any.
    func setPreferredFractionalScale(_ scale120: UInt32) {
        preferredFractionalScale120 = scale120
        fractionalScaleSink?.sendPreferredScale(scale120)
    }

    /// Apply the compositor-computed set of outputs this surface overlaps. Sends
    /// `wl_surface.enter` for newly-entered outputs and `wl_surface.leave` for
    /// departed ones (each referencing one of the surface client's bound wl_output
    /// resources), then recomputes preferred scale from the new membership. A no-op
    /// when the set is unchanged, so the presentation walk can call it every frame.
    func updateEnteredOutputs(_ ids: Set<UInt64>) {
        guard let resourceHandle, let compositor, ids != enteredOutputs else {
            return
        }
        let client = resourceHandle.clientID
        for id in ids where !enteredOutputs.contains(id) {
            guard let output = compositor.output(id: id) else { continue }
            for outputResource in output.resources(forClient: client) {
                resourceHandle.sendEnter(output: outputResource)
            }
        }
        for id in enteredOutputs where !ids.contains(id) {
            guard let output = compositor.output(id: id) else { continue }
            for outputResource in output.resources(forClient: client) {
                resourceHandle.sendLeave(output: outputResource)
            }
        }
        enteredOutputs = ids
        refreshPreferredScale()
        compositor.sceneDelegate?.surfaceOutputsChanged(self)
        // A window's subsurfaces and popups are drawn on its outputs, at its
        // scale.
        if compositor.rootSurface(of: self) === self {
            for descendant in compositor.descendants(of: self) {
                descendant.updateEnteredOutputs(ids)
            }
        }
    }

    /// Give the surface the scale it will be drawn at before it is shown, so
    /// its first buffer is already at that scale: a subsurface or popup takes
    /// its window's outputs, and a window, layer, or lock surface not yet on
    /// any output takes the scale of the output it will be shown on.
    func adoptOutputsBeforeShown() {
        guard let compositor else { return }
        let root = compositor.rootSurface(of: self)
        if root !== self {
            if !root.enteredOutputs.isEmpty { updateEnteredOutputs(root.enteredOutputs) }
            return
        }
        guard enteredOutputs.isEmpty, let outputID = outputBeforeShown(compositor),
            let output = compositor.output(id: outputID)
        else { return }
        advertisePreferredScale(
            bufferScale: Int32(bitPattern: output.state.scale),
            fractionalScale: output.state.fractionalScale)
    }

    func removeEnteredOutput(_ outputID: UInt64) {
        guard enteredOutputs.contains(outputID) else { return }
        var remaining = enteredOutputs
        remaining.remove(outputID)
        updateEnteredOutputs(remaining)
    }

    /// Recompute the preferred buffer + fractional scale as the max scale among the
    /// outputs the surface overlaps, and advertise it if it changed. Runs when
    /// the surface's outputs change and when the state of one it is on does.
    /// With no live outputs the last advertised scale is kept (sending scale 0
    /// is invalid).
    func refreshPreferredScale() {
        colorFeedbacks.forEach { $0.refresh() }
        guard resourceHandle != nil, let compositor else { return }
        var maxScale: Int32 = 0
        var maxFractionalScale = 0.0
        for id in enteredOutputs {
            if let output = compositor.output(id: id) {
                maxScale = max(maxScale, Int32(bitPattern: output.state.scale))
                maxFractionalScale = max(maxFractionalScale, output.state.fractionalScale)
            }
        }
        guard maxScale > 0 else { return }
        advertisePreferredScale(bufferScale: maxScale, fractionalScale: maxFractionalScale)
    }

    /// The output a surface will be shown on before it is: a layer or lock
    /// surface's own output, or the output a window's placement will choose.
    func outputBeforeShown(_ compositor: WlCompositor) -> UInt64? {
        if let layer = role as? ZwlrLayerSurface { return layer.outputID }
        if let lock = role as? ExtSessionLockSurface { return lock.outputID }
        return compositor.scheduling.placementOutput(surfaceID: objectId)
    }

    /// Send the preferred buffer and fractional scale where they changed.
    private func advertisePreferredScale(bufferScale: Int32, fractionalScale: Double) {
        guard let resourceHandle else { return }
        if resourceHandle.supportsPreferredBufferScale,
            bufferScale != sentPreferredBufferScale
        {
            resourceHandle.sendPreferredBufferScale(factor: bufferScale)
            sentPreferredBufferScale = bufferScale
        }
        let frac120 = UInt32(max(1.0, (fractionalScale * 120.0).rounded()))
        if frac120 != preferredFractionalScale120 { setPreferredFractionalScale(frac120) }
    }

    /// Capture pending state into a latch and reset pending. In sync mode the
    /// latch is cached for the parent commit; otherwise it applies immediately.
    @discardableResult
    func commit() -> UInt64 {
        adoptOutputsBeforeShown()
        let isInitial = !committed
        committed = true
        let commitID = nextCommitID
        nextCommitID &+= 1
        if nextCommitID == 0 { nextCommitID = 1 }
        var charges: [WaylandCharge] = []
        if let resource = protocolResource {
            let bytes =
                (pending.surfaceDamage.capacity + pending.bufferDamage.capacity)
                * MemoryLayout<WlRect>.stride
            guard let commit = resource.reserve(.commits),
                let payload = resource.reserve(.payloadBytes, bytes)
            else { return commitID }
            charges = [commit, payload]
        }
        let attachedBufferIsNonNull =
            pending.bufferAttached
            && pending.buffer?.isLive == true
        let attachedBufferSupportsExplicitSync =
            attachedBufferIsNonNull
            && pending.buffer?.retainedSemanticOwner(
                as: DmabufBuffer.self) != nil
        if pending.bufferAttached {
            committedPixels =
                attachedBufferIsNonNull
                ? pending.buffer?.retainedSemanticOwner(as: DmabufBuffer.self)?.holdsYCbCr == true
                    ? .ycbcr : .rgb
                : nil
        }
        var capturedAux = SurfaceAuxState()
        var effects = Array(pendingEffects.values)
        pendingEffects.removeAll()
        var observerStateValid = true
        let roleState = role?.captureCommitState(self) ?? .none
        let topology = subsurfaceTopology.captureCommit()
        // The children's cached updates apply with this one, so they travel
        // with it, even when it waits in the queue.
        var descendants: [SurfaceDescendantUpdate] = []
        for child in subsurfaceTopology.committedChildren where child.isEffectivelySync {
            guard let cached = child.subsurfaceTopology.cachedCommit else { continue }
            child.subsurfaceTopology.cachedCommit = nil
            descendants.append(
                SurfaceDescendantUpdate(surface: WeakReference(child), update: cached))
        }
        if !commitObservers.isEmpty {
            commitObservers.removeAll { $0.observer == nil }
            for box in commitObservers {
                guard let observer = box.observer else { continue }
                if !observer.captureSurfaceCommit(
                    self,
                    bufferAttached: pending.bufferAttached,
                    attachedBufferIsNonNull: attachedBufferIsNonNull,
                    attachedBufferSupportsExplicitSync:
                        attachedBufferSupportsExplicitSync,
                    aux: &capturedAux,
                    effects: &effects)
                {
                    observerStateValid = false
                }
            }
        }
        let readiness =
            observerStateValid && attachedBufferIsNonNull
            ? compositor?.bufferReadiness(
                of: pending.buffer, acquire: capturedAux.syncAcquire, outputIDs: enteredOutputs)
            : nil
        let use = pending.buffer.flatMap {
            compositor?.bufferUses.begin(
                $0, callbacks: pending.releaseCallbacks, releasePoint: capturedAux.syncRelease)
        }
        // What the commit shows is settled here. A buffer destroyed before it
        // shows nothing; one destroyed after it, however long the update then
        // waits to apply, keeps its contents.
        if !attachedBufferIsNonNull { pending.buffer = nil }
        if Trace.enabled {
            let zone = Trace.beginZone("desktop.surface_commit")
            Trace.plot("frame.surface", UInt64(objectId))
            Trace.plot("frame.commit", commitID)
            Trace.plot("frame.use", use?.serial ?? 0)
            Trace.plot("frame.group", use?.groupID ?? 0)
            Trace.plot("frame.acquire", UInt64(capturedAux.syncAcquire == nil ? 0 : 1))
            zone.end()
        }
        var latch = pending.capture(
            bufferUse: use,
            commitID: commitID,
            isInitial: isInitial,
            syncAcquire: capturedAux.syncAcquire,
            syncRelease: capturedAux.syncRelease,
            readiness: readiness,
            effects: effects,
            roleState: roleState,
            topology: topology,
            descendants: descendants
        )

        latch.charges = charges
        guard observerStateValid else {
            shmHistory = nil
            discardUnapplied(latch)
            return commitID
        }
        if attachedBufferIsNonNull,
            let shm = latch.buffer?.retainedSemanticOwner(as: WaylandShmBuffer.self)
        {
            // Read at commit, even when this update must wait for its
            // parent, a FIFO barrier, or an earlier update on this surface.
            let mapping = SurfaceShmMapping(
                scale: latch.bufferScale, transform: latch.bufferTransform,
                source: latch.auxViewportSource, destination: latch.auxViewportDestination)
            let rows = mapping.rows(
                shm.metadata, surface: latch.surfaceDamage, buffer: latch.bufferDamage)
            let update = WaylandShmUpdate(
                metadata: shm.metadata, rows: rows,
                after: shmHistory?.mapping == mapping && latch.offsetX == 0 && latch.offsetY == 0
                    ? shmHistory?.update : nil)
            guard let use,
                use.startRead(
                    shm, update: update,
                    completed: { [weak compositor] in
                        guard let compositor else { return }
                        compositor.serviceContentUpdates(nowNs: compositor.contentClockNow())
                    })
            else {
                shmHistory = nil
                discardUnapplied(latch)
                resourceHandle?.postNoMemory()
                return commitID
            }
            shmHistory = (mapping, update)
        } else if latch.bufferAttached || !latch.surfaceDamage.isEmpty
            || !latch.bufferDamage.isEmpty
        {
            shmHistory = nil
        }

        if isEffectivelySync {
            var next = latch
            if let prev = subsurfaceTopology.cachedCommit {
                // Only a later buffer attachment supersedes a previously cached
                // attachment. State-only commits accumulate on the cached state.
                if latch.bufferAttached, prev.bufferAttached {
                    prev.bufferUse?.finish()
                    // The replaced cached buffer was never presented.
                    for feedback in prev.presentationFeedbacks {
                        feedback.handle.sendDiscarded()
                        feedback.destroy()
                    }
                }
                next = latch.mergingCachedState(from: prev)
            }
            subsurfaceTopology.cachedCommit = next
        } else {
            submitContentUpdate(latch)
        }
        return commitID
    }

    /// Apply a latched commit to current state, snapshot it to the scene, then —
    /// per parent-commit semantics — apply the cached commits of sync children.
    func applyLatch(_ latch: SurfaceTransaction) {
        guard validateViewport(latch) else {
            discardUnapplied(latch)
            return
        }
        let willHaveBuffer = latch.bufferAttached ? latch.buffer != nil : hasCurrentBuffer
        let roleBufferPixelSize =
            latch.bufferAttached
            ? bufferPixelSize(latch.buffer)
            : committedBufferPixelSize()
        guard
            role?.validateSurfaceCommit(
                self,
                context: SurfaceRoleCommitContext(
                    bufferAttached: latch.bufferAttached,
                    willHaveBuffer: willHaveBuffer,
                    bufferPixelSize: roleBufferPixelSize,
                    bufferScale: latch.bufferScale,
                    roleState: latch.roleState)) ?? true
        else {
            discardUnapplied(latch)
            return
        }
        let damageIsComplete =
            latch.bufferAttached && !damageWasLost
            && current.bufferPixelSize == roleBufferPixelSize
            && bufferScale == latch.bufferScale && bufferTransform == latch.bufferTransform
            && (!latch.auxViewportSourceSet || latch.auxViewportSource == aux.viewportSource)
            && (!latch.auxViewportDestinationSet
                || latch.auxViewportDestination == aux.viewportDestination)
            && (!latch.auxColorSet || latch.auxColor == aux.color)
            && (!latch.auxRepresentationSet || latch.auxRepresentation == aux.representation)
        if latch.bufferAttached {
            damageWasLost = false
        } else if !latch.surfaceDamage.isEmpty || !latch.bufferDamage.isEmpty {
            // It describes the next image, not the one the surface still shows.
            damageWasLost = true
        }
        if latch.bufferAttached {
            committedBufferGeneration &+= 1
            if committedBufferGeneration == 0 { committedBufferGeneration = 1 }
            retireCurrentBuffer()
            currentBuffer = latch.buffer
            current.bufferPixelSize =
                latch.buffer == nil
                ? BufferPixelSize()
                : roleBufferPixelSize
            current.bufferUse = latch.bufferUse
            currentShmSnapshot = latch.bufferUse?.read?.image
            offsetX = latch.offsetX
            offsetY = latch.offsetY
            if roleIdentity == .cursor {
                pointerCursorSurface?.applyCommittedOffset(
                    surfaceID: objectId,
                    x: latch.offsetX,
                    y: latch.offsetY)
            }
        }
        let changesPixels =
            latch.bufferAttached || !latch.surfaceDamage.isEmpty
            || !latch.bufferDamage.isEmpty || bufferScale != latch.bufferScale
            || bufferTransform != latch.bufferTransform || latch.auxViewportSourceSet
            || latch.auxViewportDestinationSet || latch.auxAlphaMultiplierSet
            || latch.auxColorSet || latch.auxRepresentationSet
        bufferScale = latch.bufferScale
        bufferTransform = latch.bufferTransform
        if case .set(let s) = latch.opaque { opaqueRegion = s }
        if case .set(let s) = latch.input { inputRegion = s }
        if Trace.enabled {
            let zone = Trace.beginZone("desktop.apply")
            Trace.plot("frame.surface", UInt64(objectId))
            Trace.plot("frame.commit", latch.commitID)
            Trace.plot("frame.attachment", committedBufferGeneration)
            zone.end()
        }
        // A replacement attachment supersedes the old image. State-only
        // commits can tighten its bound, but cannot release it early.
        if latch.bufferAttached { earliestPresentationNs = nil }
        if let timestamp = latch.constraints.timestampNs {
            earliestPresentationNs = max(earliestPresentationNs ?? 0, timestamp)
        }
        presentation.install(
            commitID: latch.commitID,
            frameCallbacks: latch.frameCallbacks,
            feedbacks: latch.presentationFeedbacks)
        // Request a pacing opportunity without forcing a hardware flip.
        if !latch.frameCallbacks.isEmpty {
            compositor?.requestFrames(showing: self)
        }

        // Latch surface-adjacent state: sticky fields update only when set this
        // commit.
        if latch.auxViewportSourceSet { aux.viewportSource = latch.auxViewportSource }
        if latch.auxViewportDestinationSet {
            aux.viewportDestination = latch.auxViewportDestination
        }
        if latch.auxAlphaMultiplierSet {
            aux.alphaMultiplier = latch.auxAlphaMultiplier
        }
        if latch.auxColorSet {
            aux.color = latch.auxColor
        }
        if latch.auxRepresentationSet {
            aux.representation = latch.auxRepresentation
        }
        aux.syncAcquire = latch.syncAcquire
        aux.syncRelease = latch.syncRelease

        // Transaction-owned adjacent effects become observable before the scene
        // snapshot, exactly alongside the content state they were captured with.
        for effect in latch.effects { effect() }

        let pixels = committedBufferPixelSize()
        let logical = logicalSize(ofBuffer: pixels)
        let opaqueChanged: Bool
        if case .set = latch.opaque { opaqueChanged = true } else { opaqueChanged = false }
        let info = SurfaceCommit(
            surfaceID: id,
            commitID: latch.commitID,
            bufferAttached: latch.bufferAttached,
            bufferGeneration: committedBufferGeneration,
            buffer: currentBuffer,
            bufferPixelSize: pixels,
            logicalContentSize: logical,
            bufferScale: bufferScale, bufferTransform: bufferTransform,
            surfaceDamage: latch.surfaceDamage, bufferDamage: latch.bufferDamage,
            opaqueRegion: opaqueRegion, inputRegion: inputRegion, isInitialCommit: latch.isInitial,
            aux: aux, changesContent: changesPixels || opaqueChanged || latch.isInitial,
            damageIsComplete: damageIsComplete
        )
        compositor?.sceneDelegate?.surfaceCommitted(info)

        role?.roleSurfaceCommit(self, isInitial: latch.isInitial, state: latch.roleState)
        subsurfaceTopology.apply(latch.topology, owner: self)
        if !latch.topology.positions.isEmpty {
            compositor?.sceneDelegate?.surfaceChildrenMoved(self)
        }
        for descendant in latch.descendants {
            guard let child = descendant.surface.value, child.subsurfaceParent === self else {
                descendant.surface.value?.damageWasLost = true
                Self.discardUnapplied(descendant.update)
                continue
            }
            child.applyLatch(descendant.update)
        }
        if latch.constraints.setsBarrier, let compositor {
            fifoBarrierSetNs = compositor.contentClockNow()
            compositor.trackTimedSurface(self)
        }
    }

    /// Applies a synchronized subsurface's cached update once it becomes
    /// desynchronized, as its own commit.
    func applyCachedSubsurfaceCommit(_ transaction: SurfaceTransaction) {
        submitContentUpdate(transaction)
    }

    /// Applies `update` now when nothing is queued ahead of it and it is
    /// ready, and queues it otherwise.
    private func submitContentUpdate(_ update: SurfaceTransaction) {
        // A synchronized child may already have failed before the parent
        // committed. There will be no second completion to wake this queue.
        guard !update.hasFailedRead else {
            discardUnapplied(update)
            return
        }
        guard let compositor else {
            applyLatch(update)
            return
        }
        if contentQueue.isEmpty, compositor.contentUpdateIsReady(update, of: self, at: nil) {
            applyLatch(update)
            return
        }
        // Admission pressure cannot satisfy a latch dependency, including
        // one held by a synchronized descendant.
        guard contentQueue.count < Self.contentQueueLimit else {
            discardUnapplied(update)
            resourceHandle?.postNoMemory()
            return
        }
        contentQueue.append(update)
        compositor.trackTimedSurface(self)
    }

    /// The updates one surface may hold queued.
    static let contentQueueLimit = 16

    /// Applies the queued updates that are ready at `latch` (nil: between
    /// latches), in order, stopping at the first that is not. Returns whether
    /// any applied.
    @discardableResult
    func applyReadyContentUpdates(at latch: ContentLatch?) -> Bool {
        guard let compositor else { return false }
        var applied = false
        while let head = contentQueue.first {
            if head.hasFailedRead {
                discardUnapplied(contentQueue.removeFirst())
                continue
            }
            guard compositor.contentUpdateIsReady(head, of: self, at: latch) else { break }
            contentQueue.removeFirst()
            applyLatch(head)
            applied = true
        }
        return applied
    }

    private func discardUnapplied(_ latch: SurfaceTransaction) {
        damageWasLost = true
        Self.discardUnapplied(latch)
    }

    /// Returns an update's resources to the client unapplied: its buffers
    /// are released, its callbacks destroyed, and its feedback discarded,
    /// through its synchronized descendants.
    static func discardUnapplied(_ latch: SurfaceTransaction) {
        for descendant in latch.descendants {
            descendant.surface.value?.damageWasLost = true
        }
        for update in latch.subtree {
            update.bufferUse?.finish()
            for callback in update.frameCallbacks {
                callback.destroy()
            }
            for feedback in update.presentationFeedbacks {
                feedback.handle.sendDiscarded()
                feedback.destroy()
            }
        }
    }

    private func validateViewport(_ latch: SurfaceTransaction) -> Bool {
        let source =
            latch.auxViewportSourceSet
            ? latch.auxViewportSource
            : aux.viewportSource
        let destination =
            latch.auxViewportDestinationSet
            ? latch.auxViewportDestination
            : aux.viewportDestination
        guard let source else { return true }
        if destination == nil,
            source.width.rounded(.towardZero) != source.width
                || source.height.rounded(.towardZero) != source.height
        {
            viewport?.postError(
                .badSize,
                "fractional viewport source requires a destination size")
            return false
        }
        let pixels =
            latch.bufferAttached
            ? bufferPixelSize(latch.buffer)
            : committedBufferPixelSize()
        guard pixels.width != 0, pixels.height != 0 else { return true }
        let unviewported = SurfaceBufferMapping(
            pixels: pixels, scale: latch.bufferScale, transform: latch.bufferTransform
        ).logicalSize(destination: nil)
        let maxX = source.x + source.width
        let maxY = source.y + source.height
        guard maxX.isFinite, maxY.isFinite,
            source.x >= 0, source.y >= 0,
            maxX <= unviewported.width,
            maxY <= unviewported.height
        else {
            viewport?.postError(
                .outOfBuffer,
                "viewport source lies outside the transformed, scaled buffer")
            return false
        }
        return true
    }

    func setPendingAlphaMultiplier(_ factor: UInt32) {
        pending.alphaMultiplier = factor
        pending.alphaMultiplierSet = true
    }

    /// Declare the color space of the surface's content from the next
    /// commit on; nil declares none, which reads as sRGB.
    func setPendingColor(_ color: SurfaceColor?) {
        pending.color = color
        pending.colorSet = true
    }

    /// Declare how the surface's buffers stand for colors from the next
    /// commit on.
    func setPendingRepresentation(_ representation: SurfaceRepresentation) {
        pending.representation = representation
        pending.representationSet = true
    }

    /// The scale the surface is asked to draw at: the largest among the
    /// outputs it is on.
    var preferredScale: Double { Double(preferredFractionalScale120) / 120 }

    /// The scale the client draws at: its committed buffer's pixels per
    /// logical pixel. Nil before the surface shows content.
    var drawnScale: Double? {
        let width = bufferMapping.shownUpright.width
        guard width > 0, committedLogicalWidth > 0 else { return nil }
        return width / committedLogicalWidth
    }

    private func committedBufferPixelSize() -> BufferPixelSize {
        current.bufferPixelSize
    }

    /// The logical size the surface would have once `update` applies: its
    /// buffer's, or the current one where it attaches none, under its scale,
    /// transform, and viewport.
    func logicalSize(after update: SurfaceTransaction) -> SurfaceLogicalSize {
        SurfaceBufferMapping(
            pixels: update.bufferAttached
                ? bufferPixelSize(update.buffer) : committedBufferPixelSize(),
            scale: update.bufferScale, transform: update.bufferTransform,
            viewportSource: update.auxViewportSourceSet
                ? update.auxViewportSource : aux.viewportSource,
            clientScale: clientScale
        ).logicalSize(
            destination: update.auxViewportDestinationSet
                ? update.auxViewportDestination : aux.viewportDestination)
    }

    private func bufferPixelSize(
        _ buffer: WaylandResourceReference<WlBufferServer>?
    ) -> BufferPixelSize {
        guard let buffer else { return BufferPixelSize() }
        if let shm = buffer.shmMetadata {
            return BufferPixelSize(
                width: UInt32(shm.width),
                height: UInt32(shm.height))
        }
        if let dmabuf = buffer.retainedSemanticOwner(
            as: DmabufBuffer.self)
        {
            return BufferPixelSize(
                width: dmabuf.contents.width, height: dmabuf.contents.height)
        }
        return BufferPixelSize()
    }

    private func retireSurfaceContent() {
        for update in contentQueue { Self.discardUnapplied(update) }
        contentQueue.removeAll()
        if let cached = subsurfaceTopology.cachedCommit {
            subsurfaceTopology.cachedCommit = nil
            Self.discardUnapplied(cached)
        }
        retireCurrentBuffer()
        for callback in pending.releaseCallbacks { callback.destroy() }
        pending.releaseCallbacks.removeAll()
    }

    isolated deinit {
        retireSurfaceContent()
        // Outstanding frame callbacks never presented: destroy their resources so
        // they don't dangle. (Their resources belong to the client and would
        // otherwise be cleaned up only at client teardown.)
        presentation.destroyAll()
        for cb in pending.frameCallbacks {
            cb.destroy()
        }
        // Presentation feedbacks for never-presented content are discarded.
        for fb in pending.presentationFeedbacks {
            fb.handle.sendDiscarded()
            fb.destroy()
        }

    }

    /// Announce this surface's destruction to the graph around it.
    ///
    /// Every reference reached here is `weak`, but what they reach is not:
    /// `sceneDelegate` lands in a router driver that outlives this surface and
    /// reads the `RouterHost` `unowned`. Run from `deinit`, that read happens
    /// during whatever teardown released this surface, by which point the host
    /// may already be deinitialized -- and a `deinit` cannot know. Destruction
    /// of the protocol resource is when a surface actually goes away, and the whole
    /// graph is still standing then, so the announcement belongs here and
    /// `deinit` is left to release what this surface owns.
    ///
    /// A surface built without a resource, as the state-machine fixtures are,
    /// is never announced. Such a fixture has no client to have destroyed it.
    func willDestroyResourceOwner() {
        // Register the final GPU use before scene teardown can retire it.
        // Other owners may retain the surface beyond protocol destruction.
        retireSurfaceContent()
        fifoBarrierSetNs = nil
        xwaylandAssociation?.withdraw()
        xwaylandAssociation = nil
        role?.roleSurfaceDestroyed(self)
        detachFromParent()
        detachSubsurfaceChildren()
        let destroyedSurfaceID = objectId
        pointerCursorSurface?.unbind(surfaceID: destroyedSurfaceID)
        compositor?.removeSurface(self)
        compositor?.sceneDelegate?.surfaceDestroyed(
            surfaceID: id, clientSurfaceID: renderClientSurfaceID)
    }
}

/// Weak box for the surface's commit-observer list (Rule 9).
@MainActor
private final class WeakCommitObserver {
    weak var observer: (any WlSurfaceCommitObserver)?
    init(_ observer: any WlSurfaceCommitObserver) { self.observer = observer }
}
