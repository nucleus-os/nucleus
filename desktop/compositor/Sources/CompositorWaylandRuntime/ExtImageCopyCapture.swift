// ext-image-capture-source-v1 and ext-image-copy-capture-v1: a privileged
// client names what to capture (an output or a listed toplevel), opens a
// session that tells it the buffers the source takes, and captures frames into
// buffers it attaches. A session's first frame copies what the source shows
// now; each later frame waits until the source changes and reports what
// changed since the frame before. Frames go through the compositor's one
// output capture path.

import Glibc
import CompositorServer
import LinuxPrimitives
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

/// What an image capture source captures.
enum ImageCaptureSource: Equatable {
    case output(UInt64)
    case toplevel(UInt64)
    /// A source made from an output or toplevel already gone: its sessions
    /// stop at once.
    case gone
}

/// An `ext_image_capture_source_v1`: an opaque name for what to capture.
@MainActor
final class ImageCaptureSourceObject: ExtImageCaptureSourceV1Requests {
    let source: ImageCaptureSource

    init(source: ImageCaptureSource) {
        self.source = source
    }
}

/// Makes capture sources from outputs.
@MainActor
final class ExtOutputImageCaptureSourceManager: ExtOutputImageCaptureSourceManagerV1Requests {
    func createSource(
        _ request: WaylandRequest<ExtOutputImageCaptureSourceManagerV1Server>,
        source: WlNewId<ExtImageCaptureSourceV1Server>,
        output: WaylandBorrowedObject<WlOutputServer>
    ) {
        let id = output.output?.outputId ?? 0
        _ = source.create(owner: { _ in
            ImageCaptureSourceObject(source: id == 0 ? .gone : .output(id))
        })
    }
}

/// Makes capture sources from the window list's handles.
@MainActor
final class ExtForeignToplevelImageCaptureSourceManager:
    ExtForeignToplevelImageCaptureSourceManagerV1Requests
{
    private let list: ExtForeignToplevelList

    init(list: ExtForeignToplevelList) {
        self.list = list
    }

    func createSource(
        _ request: WaylandRequest<ExtForeignToplevelImageCaptureSourceManagerV1Server>,
        source: WlNewId<ExtImageCaptureSourceV1Server>,
        toplevel_handle: WaylandBorrowedObject<ExtForeignToplevelHandleV1Server>
    ) {
        let window = list.windowID(of: toplevel_handle)
        _ = source.create(owner: { _ in
            ImageCaptureSourceObject(source: window.map { .toplevel($0) } ?? .gone)
        })
    }
}

/// The buffers a session's source takes.
struct ImageCaptureConstraints: Equatable {
    var width: UInt32
    var height: UInt32
    /// The render node of the GPU that renders the capture, and the layouts
    /// it samples: the output's own, or for a window that of the output it
    /// is on.
    var device: UInt64 = 0
    var sampledFormats: [RenderDmabufFormat] = []
}

/// The copy-capture manager: opens sessions on sources and copies their
/// frames through `capture`. It watches the window model, so a session on a
/// window that closes stops.
@MainActor
final class ExtImageCopyCaptureManager: ExtImageCopyCaptureManagerV1Requests,
    DesktopModelObserver
{
    /// DRM fourccs and `wl_shm` formats a capture writes: XRGB8888 and
    /// ARGB8888, whose bytes are the copy's BGRA rows.
    static let formats: [(drm: UInt32, shm: WlShmFormat)] = [
        (0x3432_5258, .xrgb8888), (0x3432_5241, .argb8888),
    ]

    let server: any CaptureSources
    weak var capture: RouterRenderDriver?
    /// The layers a capture of a window draws, nil while it has none.
    var windowLayers: (UInt64) -> WindowCaptureLayers? = { _ in nil }
    private var sessions: [WeakImageCopyCaptureSession] = []

    init(server: any CaptureSources) {
        self.server = server
    }

    /// Watch the window model for windows that change or close.
    func start() { server.addObserver(self) }

    func desktopModelDidChange(_ changes: [DesktopChange]) {
        for change in changes {
            switch change {
            case .windowChanged(let id):
                for session in liveSessions where session.source == .toplevel(id) {
                    session.sourceChanged()
                }
            case .windowRemoved(let id):
                for session in liveSessions where session.source == .toplevel(id) {
                    session.stop()
                }
            default: break
            }
        }
    }

    /// The window whose layers are in `contextID` changed what it shows:
    /// its sessions' waiting frames take it.
    func windowContentChanged(contextID: UInt32) {
        for session in liveSessions {
            guard case .toplevel(let id) = session.source,
                windowLayers(id)?.contextID == contextID
            else { continue }
            session.sourceContentChanged()
        }
    }

    func createSession(
        _ request: WaylandRequest<ExtImageCopyCaptureManagerV1Server>,
        session: WlNewId<ExtImageCopyCaptureSessionV1Server>,
        source: WaylandBorrowedObject<ExtImageCaptureSourceV1Server>,
        options: ExtImageCopyCaptureManagerV1Options
    ) {
        guard options.subtracting(.paintCursors).isEmpty else {
            request.postError(.invalidOption, message: "unknown session option")
            return
        }
        let captured = source.owner(as: ImageCaptureSourceObject.self)?.source ?? .gone
        _ = session.create(
            owner: {
                ExtImageCopyCaptureSession(
                    resource: $0, manager: self, source: captured,
                    paintsCursor: options.contains(.paintCursors))
            },
            installed: { created in
                self.sessions.removeAll { $0.session == nil }
                self.sessions.append(WeakImageCopyCaptureSession(session: created))
                created.start()
            })
    }

    func createPointerCursorSession(
        _ request: WaylandRequest<ExtImageCopyCaptureManagerV1Server>,
        session: WlNewId<ExtImageCopyCaptureCursorSessionV1Server>,
        source: WaylandBorrowedObject<ExtImageCaptureSourceV1Server>,
        pointer: WaylandBorrowedObject<WlPointerServer>
    ) {
        _ = session.create(owner: { _ in ExtImageCopyCaptureCursorSession(manager: self) })
    }

    /// The constraints of `source` now; nil when it cannot be captured.
    func constraints(of source: ImageCaptureSource) -> ImageCaptureConstraints? {
        var constraints: ImageCaptureConstraints
        let outputID: UInt64
        switch source {
        case .output(let id):
            guard let params = server.captureParameters(outputID: id)
            else { return nil }
            constraints = ImageCaptureConstraints(width: params.width, height: params.height)
            outputID = id
        case .toplevel(let id):
            guard let layers = windowLayers(id) else { return nil }
            constraints = ImageCaptureConstraints(
                width: layers.pixelWidth, height: layers.pixelHeight)
            outputID = layers.outputID
        case .gone:
            return nil
        }
        if let device = server.renderDevice(drawing: outputID) {
            constraints.device = device.mainDevice
            constraints.sampledFormats = device.sampledFormats
        }
        return constraints
    }

    /// The DMA-BUF layouts a capture under `constraints` renders into: each
    /// capture format with the modifiers its GPU imports it with.
    static func dmabufFormats(
        _ constraints: ImageCaptureConstraints
    ) -> [(format: UInt32, modifiers: [UInt64])] {
        formats.map { format in
            var modifiers = constraints.sampledFormats.filter { $0.format == format.drm }
                .map(\.modifier)
            if !modifiers.contains(0) { modifiers.insert(0, at: 0) }
            return (format.drm, modifiers)
        }
    }

    /// `outputID` changed mode or scale: its sessions take new buffers.
    func outputChanged(_ outputID: UInt64) {
        for session in liveSessions where session.source == .output(outputID) {
            session.sourceChanged()
        }
    }

    /// `outputID` is gone: its sessions stop.
    func outputRemoved(_ outputID: UInt64) {
        for session in liveSessions where session.source == .output(outputID) {
            session.stop()
        }
    }

    private var liveSessions: [ExtImageCopyCaptureSession] {
        sessions.compactMap(\.session)
    }
}

private struct WeakImageCopyCaptureSession {
    weak var session: ExtImageCopyCaptureSession?
}

/// One capture session: the constraints its source takes, and at most one
/// frame at a time.
@MainActor
@safe final class ExtImageCopyCaptureSession: ExtImageCopyCaptureSessionV1Requests {
    let resource: WaylandResourceHandle<ExtImageCopyCaptureSessionV1Server>
    private weak var manager: ExtImageCopyCaptureManager?
    let source: ImageCaptureSource
    private let paintsCursor: Bool
    private(set) var constraints: ImageCaptureConstraints?
    private weak var frame: ExtImageCopyCaptureFrame?
    /// What the last ready frame held; nil until the first.
    private var mark: OutputCaptureMark?
    /// A window capture's frame waiting for the window to change, and its
    /// buffer.
    private var waiting:
        (frame: ExtImageCopyCaptureFrame, buffer: WaylandResourceReference<WlBufferServer>)?
    private(set) var stopped = false
    /// The buffers a frame of the session is known to have filled. Only what
    /// one of these holds is kept: a failed capture leaves a buffer in parts.
    private var filled = WeakObjectList<DmabufBuffer>()

    init(
        resource: WaylandResourceHandle<ExtImageCopyCaptureSessionV1Server>,
        manager: ExtImageCopyCaptureManager, source: ImageCaptureSource, paintsCursor: Bool
    ) {
        self.resource = resource
        self.manager = manager
        self.source = source
        self.paintsCursor = paintsCursor
    }

    isolated deinit {
        frame?.fail(.stopped)
    }

    /// Tell the client the source's constraints, or stop when it has none.
    func start() {
        guard let manager, let constraints = manager.constraints(of: source) else {
            return stop()
        }
        self.constraints = constraints
        resource.sendBufferSize(width: constraints.width, height: constraints.height)
        for format in ExtImageCopyCaptureManager.formats {
            resource.sendShmFormat(format: format.shm)
        }
        var device = dev_t(constraints.device)
        resource.sendDmabufDevice(device: withUnsafeBytes(of: &device) { unsafe Array($0) })
        for layout in ExtImageCopyCaptureManager.dmabufFormats(constraints) {
            resource.sendDmabufFormat(format: layout.format, modifiers: layout.modifiers)
        }
        resource.sendDone()
    }

    /// The source's constraints may have changed: resend them, and fail a
    /// waiting frame whose buffer no longer fits.
    func sourceChanged() {
        guard !stopped else { return }
        let previous = constraints
        guard manager?.constraints(of: source) != previous else { return }
        start()
        frame?.fail(.bufferConstraints)
    }

    /// The source is gone: no more frames.
    func stop() {
        guard !stopped else { return }
        stopped = true
        resource.sendStopped()
        frame?.fail(.stopped)
    }

    func createFrame(
        _ request: WaylandRequest<ExtImageCopyCaptureSessionV1Server>,
        frame newFrame: WlNewId<ExtImageCopyCaptureFrameV1Server>
    ) {
        guard frame == nil else {
            request.postError(.duplicateFrame, message: "the session already has a frame")
            return
        }
        frame = newFrame.create(owner: {
            ExtImageCopyCaptureFrame(resource: $0, session: self)
        })
    }

    /// Copy the source's frame into `buffer` for `frame`.
    fileprivate func capture(
        _ frame: ExtImageCopyCaptureFrame, into buffer: WaylandResourceReference<WlBufferServer>
    ) -> UInt64? {
        guard !stopped, let manager, let capture = manager.capture else {
            frame.fail(stopped ? .stopped : .unknown)
            return nil
        }
        let current = manager.constraints(of: source)
        guard let current, current == constraints else {
            sourceChanged()
            frame.fail(.bufferConstraints)
            return nil
        }
        guard Self.fits(buffer, current) else {
            frame.fail(.bufferConstraints)
            return nil
        }
        let full = WlRect(x: 0, y: 0, width: Int32(current.width), height: Int32(current.height))
        guard case .output(let outputID) = source else {
            // A window's first frame copies it now; later frames wait for it
            // to change.
            guard mark != nil else { return captureWindow(frame, into: buffer, full: full) }
            waiting = (frame, buffer)
            return nil
        }
        let dmabuf = buffer.retainedSemanticOwner(as: DmabufBuffer.self)
        var wasFilled = false
        if let dmabuf {
            wasFilled = filled.first { $0 === dmabuf } != nil
            filled.remove(dmabuf)
        }
        let id = capture.captureOutput(
            OutputCaptureRequest(
                outputID: outputID, sourceRegion: nil, width: current.width,
                height: current.height, buffer: buffer, paintsCursor: paintsCursor,
                waitsForChange: mark != nil, previous: mark,
                stale: wasFilled ? frame.stale : nil)
        ) { [weak self, weak frame, weak dmabuf] result in
            guard let frame else { return }
            guard let result else { return frame.fail(.unknown) }
            self?.mark = result.mark
            if let dmabuf { self?.filled.append(dmabuf) }
            frame.ready(result, full: full)
        }
        if id == nil { frame.fail(.unknown) }
        return id
    }

    /// The window changed: a frame waiting for it copies it now.
    func sourceContentChanged() {
        guard let (frame, buffer) = waiting else { return }
        waiting = nil
        guard let constraints, !stopped else { return }
        frame.started(
            captureWindow(
                frame, into: buffer,
                full: WlRect(
                    x: 0, y: 0, width: Int32(constraints.width),
                    height: Int32(constraints.height))))
    }

    /// Copy the window as it is now into `buffer` for `frame`.
    private func captureWindow(
        _ frame: ExtImageCopyCaptureFrame, into buffer: WaylandResourceReference<WlBufferServer>,
        full: WlRect
    ) -> UInt64? {
        guard case .toplevel(let windowID) = source, let manager,
            let layers = manager.windowLayers(windowID),
            let capture = manager.capture
        else {
            frame.fail(.unknown)
            return nil
        }
        let id = capture.captureWindow(layers, into: buffer) { [weak self, weak frame] takenNs in
            guard let frame else { return }
            guard let takenNs else { return frame.fail(.unknown) }
            let mark = OutputCaptureMark(frame: 0, cursor: nil)
            self?.mark = mark
            frame.ready(
                OutputCaptureResult(presentationNs: takenNs, mark: mark, damage: nil), full: full)
        }
        if id == nil { frame.fail(.unknown) }
        return id
    }

    /// Whether `buffer` is a capture format at the source's size.
    private static func fits(
        _ buffer: WaylandResourceReference<WlBufferServer>, _ constraints: ImageCaptureConstraints
    ) -> Bool {
        let formats = ExtImageCopyCaptureManager.formats
        if let shm = buffer.shmMetadata {
            return formats.contains { $0.shm.rawValue == shm.format }
                && UInt32(shm.width) == constraints.width
                && UInt32(shm.height) == constraints.height
                && shm.stride >= shm.width * 4
        }
        if let dmabuf = buffer.retainedSemanticOwner(as: DmabufBuffer.self) {
            return formats.contains { $0.drm == dmabuf.contents.drmFormat }
                && dmabuf.contents.width == constraints.width
                && dmabuf.contents.height == constraints.height
        }
        return false
    }
}

/// One frame of a session: a buffer to capture into, captured once.
@MainActor
@safe final class ExtImageCopyCaptureFrame: ExtImageCopyCaptureFrameV1Requests {
    private let resource: WaylandResourceHandle<ExtImageCopyCaptureFrameV1Server>
    private weak var session: ExtImageCopyCaptureSession?
    private var buffer: WaylandResourceReference<WlBufferServer>?
    private var captured = false
    private var finished = false
    private var captureID: UInt64?
    /// What the client says its buffer lacks of the session's last frame.
    fileprivate private(set) var stale: [WlRect] = []

    init(
        resource: WaylandResourceHandle<ExtImageCopyCaptureFrameV1Server>,
        session: ExtImageCopyCaptureSession
    ) {
        self.resource = resource
        self.session = session
    }

    isolated deinit {
        session?.cancelCapture(captureID, of: self)
    }

    func attachBuffer(
        _ request: WaylandRequest<ExtImageCopyCaptureFrameV1Server>,
        buffer: WaylandBorrowedObject<WlBufferServer>
    ) {
        guard !captured else {
            request.postError(.alreadyCaptured, message: "the frame was already captured")
            return
        }
        self.buffer = buffer.retainBuffer()
    }

    func damageBuffer(
        _ request: WaylandRequest<ExtImageCopyCaptureFrameV1Server>,
        x: Int32, y: Int32, width: Int32, height: Int32
    ) {
        guard !captured else {
            request.postError(.alreadyCaptured, message: "the frame was already captured")
            return
        }
        guard x >= 0, y >= 0, width > 0, height > 0 else {
            request.postError(.invalidBufferDamage, message: "invalid buffer damage")
            return
        }
        SurfaceDamage.append(WlRect(x: x, y: y, width: width, height: height), to: &stale)
    }

    func capture(_ request: WaylandRequest<ExtImageCopyCaptureFrameV1Server>) {
        guard !captured else {
            request.postError(.alreadyCaptured, message: "the frame was already captured")
            return
        }
        guard let buffer else {
            request.postError(.noBuffer, message: "no buffer attached")
            return
        }
        captured = true
        guard let session else { return fail(.stopped) }
        captureID = session.capture(self, into: buffer)
    }

    fileprivate func ready(_ result: OutputCaptureResult, full: WlRect) {
        guard !finished else { return }
        finished = true
        captureID = nil
        buffer = nil
        resource.sendTransform(transform: .normal)
        let damage = result.damage.flatMap { $0.isEmpty ? nil : $0 } ?? [full]
        for rect in damage {
            resource.sendDamage(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
        }
        let ns = result.presentationNs
        let seconds = ns / 1_000_000_000
        resource.sendPresentationTime(
            tv_sec_hi: UInt32(truncatingIfNeeded: seconds >> 32),
            tv_sec_lo: UInt32(truncatingIfNeeded: seconds),
            tv_nsec: UInt32(truncatingIfNeeded: ns % 1_000_000_000))
        resource.sendReady()
    }

    /// A capture that waited started as `id`.
    fileprivate func started(_ id: UInt64?) {
        guard !finished else { return }
        captureID = id
    }

    fileprivate func fail(_ reason: ExtImageCopyCaptureFrameV1FailureReason) {
        guard !finished else { return }
        finished = true
        session?.cancelCapture(captureID, of: self)
        captureID = nil
        buffer = nil
        resource.sendFailed(reason: reason)
    }
}

extension ExtImageCopyCaptureSession {
    fileprivate func cancelCapture(_ id: UInt64?, of frame: ExtImageCopyCaptureFrame) {
        if waiting?.frame === frame { waiting = nil }
        guard let id else { return }
        switch source {
        case .output: manager?.capture?.cancelOutputCapture(id)
        case .toplevel: manager?.capture?.cancelWindowCapture(id)
        case .gone: break
        }
    }
}

/// A pointer's cursor session. Captures draw the cursor into their frames
/// when asked to (`paint_cursors`); the cursor is not offered as an image of
/// its own, so this session never enters a source and its capture session
/// stops at once.
@MainActor
final class ExtImageCopyCaptureCursorSession: ExtImageCopyCaptureCursorSessionV1Requests {
    private weak var manager: ExtImageCopyCaptureManager?
    private var madeSession = false

    init(manager: ExtImageCopyCaptureManager) {
        self.manager = manager
    }

    func getCaptureSession(
        _ request: WaylandRequest<ExtImageCopyCaptureCursorSessionV1Server>,
        session: WlNewId<ExtImageCopyCaptureSessionV1Server>
    ) {
        guard !madeSession else {
            request.postError(.duplicateSession, message: "the cursor session has a session")
            return
        }
        madeSession = true
        guard let manager else { return }
        _ = session.create(
            owner: {
                ExtImageCopyCaptureSession(
                    resource: $0, manager: manager, source: .gone, paintsCursor: false)
            },
            installed: { $0.start() })
    }
}
