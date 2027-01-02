// What a view that draws its own GPU content does around the drawing: wait for
// the host, prepare off the UI actor, ask for frames only while there is
// something to show, lend each image once, and stop on the first failure.
//
// The device work sits behind `GPUViewSession`, so every transition here runs
// in tests without a GPU.

import BitmeadowDiagnostics
package import BitmeadowUI

/// A renderer on one device, with the images it draws for one view.
///
/// Its owner is the lifecycle, which drops it to release the device's objects.
@MainActor
package protocol GPUViewSession: AnyObject {
    associatedtype Content
    /// An image of one size with the resources its drawing needs.
    associatedtype Image: AnyObject

    /// Throws when the device can draw nothing more. Its images may then never
    /// come back, so this is asked before looking for a free one.
    func checkDevice() throws
    /// Whether a frame can begin now without waiting for the GPU.
    var canBeginFrame: Bool { get }
    func makeImage(size: ExternalImageView.PixelSize) throws -> Image
    /// Whether neither the GPU nor the host uses the image any more.
    func isFree(_ image: Image) -> Bool
    func draw(_ content: Content, into image: Image) throws
    /// Hand the drawn image to the host. When this throws, the host took
    /// nothing, and the GPU may still be drawing.
    func present(_ image: Image) throws
}

/// What the view's host offers at one moment.
package enum GPUViewHost<Target: Equatable> {
    /// The host composites no external images.
    case unavailable
    /// The host or the view's window is not ready yet.
    case pending
    /// The view has no area to draw.
    case empty
    /// Frames go to `Target` at this size.
    case ready(Target, ExternalImageView.PixelSize)
}

package enum GPUViewPhase {
    case waiting
    case preparing
    case ready
    case failed(any Error)
}

/// One opportunity to supply content.
package struct GPUViewOpportunity {
    package let time: FrameTime
    /// Seconds since the last update, or zero for the first after a rest.
    package let elapsed: Double
    package let size: ExternalImageView.PixelSize
}

@MainActor
package final class GPUViewLifecycle<Session: GPUViewSession, Target: Equatable> {
    package typealias Update = (content: Session.Content, continues: Bool)

    /// Images that exist at once: one shown, one waiting and one being drawn.
    package static var imageLimit: Int { 3 }

    package private(set) var phase = GPUViewPhase.waiting
    package var phaseDidChange: ((GPUViewPhase) -> Void)?
    /// Receives the content of each image the host accepted.
    package var didSubmit: ((Session.Content) -> Void)?
    /// Supplies content. Nil leaves the view as it is and rests.
    package var update: ((GPUViewOpportunity) -> Update?)? {
        didSet { setNeedsUpdate() }
    }

    private weak var owner: View?
    private let host: () -> GPUViewHost<Target>
    private let prepare: @MainActor (Target) async throws -> Session

    private var request: FrameRequest?
    private var target: Target?
    private var preparation: Task<Void, Never>?
    /// Names the current preparation, so an abandoned one changes nothing.
    private var attempt: UInt64 = 0
    private var session: Session?
    private var images: [(size: ExternalImageView.PixelSize, image: Session.Image)] = []

    private var needsUpdate = true
    private var continues = false
    /// The newest content no image has taken yet.
    private var pending: Session.Content?
    private var updatedSize: ExternalImageView.PixelSize?
    private var lastUpdate: UInt64?
    /// The view left its window, so the next host may use another device.
    private var hostMayDiffer = false
    private var isEmpty = false

    /// Ask for frames through `owner`, which owns this lifecycle.
    package init(
        owner: View,
        host: @escaping () -> GPUViewHost<Target>,
        prepare: @escaping @MainActor (Target) async throws -> Session
    ) {
        self.owner = owner
        self.host = host
        self.prepare = prepare
        requestFramesIfNeeded()
    }

    isolated deinit { preparation?.cancel() }

    /// Call `update` at the next opportunity. Also call this when the owner's
    /// size changes.
    package func setNeedsUpdate() {
        needsUpdate = true
        isEmpty = false
        requestFramesIfNeeded()
    }

    /// The owner is leaving its window. The host drops what it showed, so a
    /// return needs a new image even if nothing moved.
    package func ownerWillDetach() {
        hostMayDiffer = true
        lastUpdate = nil
        setNeedsUpdate()
    }

    /// The host lost its device or opened another. Release everything made on
    /// the old one now, even at rest, since the host may need that before it
    /// can open the next. A failure ends too: it was the old device's.
    package func hostDeviceDidChange() {
        abandonSession()
        needsUpdate = true
        isEmpty = false
        if case .waiting = phase {} else { change(to: .waiting) }
        requestFramesIfNeeded()
    }

    /// Discard a failure and prepare again.
    package func retry() {
        guard case .failed = phase else { return }
        needsUpdate = true
        isEmpty = false
        change(to: .waiting)
        requestFramesIfNeeded()
    }

    // MARK: - Demand

    private var wantsFrames: Bool {
        guard !isEmpty else { return false }
        switch phase {
        case .failed: return false
        case .waiting: return true
        // Completion asks again. Only another host needs a look before then.
        case .preparing: return hostMayDiffer
        case .ready: return needsUpdate || continues || pending != nil
        }
    }

    private func requestFramesIfNeeded() {
        guard request == nil, wantsFrames else { return }
        request = owner?.requestFramesWhileVisible { [weak self] time, resumed in
            self?.frame(time, resumed: resumed)
        }
    }

    private func frame(_ time: FrameTime, resumed: Bool) {
        if resumed { lastUpdate = nil }
        step(time)
        if !wantsFrames {
            request?.cancel()
            request = nil
        }
    }

    // MARK: - Host and preparation

    private func step(_ time: FrameTime) {
        switch host() {
        case .unavailable:
            fail(ExternalImageError.unavailable)
        case .pending:
            needsUpdate = true
        case .empty:
            isEmpty = true
        case .ready(let destination, let size):
            hostMayDiffer = false
            if destination != target {
                begin(on: destination)
            } else if let session {
                supply(session, size: size, at: time)
            }
        }
    }

    private func begin(on destination: Target) {
        abandonSession()
        target = destination
        needsUpdate = true
        let attempt = attempt
        preparation = Task { [weak self, prepare] in
            let result: Result<Session, any Error>
            do {
                // The view may have gone or moved before this task began.
                try Task.checkCancellation()
                result = .success(try await prepare(destination))
            } catch {
                result = .failure(error)
            }
            self?.finish(attempt, result)
        }
        change(to: .preparing)
    }

    private func finish(_ finished: UInt64, _ result: Result<Session, any Error>) {
        guard finished == attempt else { return }
        preparation = nil
        switch result {
        case .success(let prepared):
            session = prepared
            change(to: .ready)
            requestFramesIfNeeded()
        case .failure(let error):
            fail(error)
        }
    }

    private func abandonSession() {
        attempt += 1
        preparation?.cancel()
        preparation = nil
        session = nil
        images = []
        target = nil
        pending = nil
        continues = false
        updatedSize = nil
        lastUpdate = nil
    }

    /// A failed view shows nothing and the rest of the window draws on, so
    /// the reason goes to the log whether or not the owner watches the phase.
    private func fail(_ error: any Error) {
        abandonSession()
        BitmeadowLogger(subsystem: "gpu-view").error("a GPU view stopped drawing: \(error)")
        change(to: .failed(error))
    }

    /// The handler may retry or show another view, so callers read the state
    /// again afterward.
    private func change(to next: GPUViewPhase) {
        phase = next
        phaseDidChange?(next)
    }

    // MARK: - Drawing

    private func supply(
        _ session: Session, size: ExternalImageView.PixelSize, at time: FrameTime
    ) {
        if needsUpdate || continues || size != updatedSize {
            advance(size: size, at: time)
            // The application may have moved the view or replaced its state.
            guard self.session === session, !hostMayDiffer else { return }
        }
        guard let content = pending else { return }
        do {
            try session.checkDevice()
        } catch {
            return fail(error)
        }

        images.removeAll { $0.size != size && session.isFree($0.image) }
        let free = images.first { $0.size == size && session.isFree($0.image) }?.image
        guard free != nil || images.count < Self.imageLimit, session.canBeginFrame else { return }
        let image: Session.Image
        do {
            image = try free ?? session.makeImage(size: size)
            if free == nil { images.append((size, image)) }
            try session.draw(content, into: image)
        } catch {
            return fail(error)
        }
        do {
            try session.present(image)
        } catch let error as ExternalImageError where error.meansAnotherSize {
            // The GPU still draws into the refused image. Never lend it again.
            images.removeAll { $0.image === image }
            needsUpdate = true
            return
        } catch {
            return fail(error)
        }
        pending = nil
        #if !arch(wasm32)
        didSubmit?(content)
        #endif
    }

    #if arch(wasm32)
    // The browser host accepts a drawing request before the render worker
    // can validate shaders. Ignore results from an abandoned device or view.
    package func completed(
        _ sender: Session, content: Session.Content, result: Result<Void, any Error>
    ) {
        guard session === sender, !hostMayDiffer else { return }
        switch result {
        case .success: didSubmit?(content)
        case .failure(let error): fail(error)
        }
    }
    #endif

    private func advance(size: ExternalImageView.PixelSize, at time: FrameTime) {
        let now = time.targetPresentationNanoseconds
        let elapsed = lastUpdate.map { now > $0 ? Double(now - $0) / 1e9 : 0 } ?? 0
        // Clear first: the application may ask for another update from here.
        needsUpdate = false
        updatedSize = size
        lastUpdate = now
        let next = update?(GPUViewOpportunity(time: time, elapsed: elapsed, size: size))
        pending = next?.content
        continues = next?.continues ?? false
        if !continues { lastUpdate = nil }
    }
}

extension ExternalImageError {
    /// The view changed size between its update and the image's arrival.
    fileprivate var meansAnotherSize: Bool {
        switch self {
        case .noPixels, .sizeMismatch: true
        case .unavailable, .rejected: false
        }
    }
}
