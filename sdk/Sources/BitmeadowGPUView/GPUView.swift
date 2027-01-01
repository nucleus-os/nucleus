// A view whose content an application draws on the GPU. The application
// supplies a renderer and the values each frame needs. The view opens the
// window renderer's device, prepares off the UI actor, reuses images, follows
// the view's size and stops asking for frames when nothing moves.

public import Bitmeadow
// `Bitmeadow` is not re-exported, so a file that only draws can name its own
// types as the UI toolkit does.
@_exported public import BitmeadowGPU

internal import GPUViewLifecycle
#if os(Windows)
internal import WindowsImages
#elseif arch(wasm32)
internal import WebImages
#endif

extension TextureFormat {
    /// The format of the image a `GPUView` shows, for the pipelines that draw
    /// it: RGBA on Android and in a browser, and BGRA elsewhere.
    public static var gpuViewOutput: TextureFormat {
        #if os(Android) || arch(wasm32)
        .rgba8UnormSrgb
        #else
        .bgra8UnormSrgb
        #endif
    }
}

/// A size in backing pixels.
public struct GPUViewSize: Sendable, Equatable, Hashable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    init(_ size: ExternalImageView.PixelSize) {
        self.init(width: size.width, height: size.height)
    }
}

/// Draws one kind of content. `GPUView`'s `prepare` creates it on a worker.
/// On the Web the render worker owns it and takes Sendable content. On
/// native hosts drawing uses the UI actor. A final class is simplest, and
/// needs no `Sendable`. A struct that holds pipelines or buffers is
/// `~Copyable`, as they are, and its initializer must create everything that
/// can throw before it sets a stored property.
public protocol GPUViewRenderer: ~Copyable {
    /// The values one frame needs, taken on the UI actor.
    #if arch(wasm32)
    associatedtype Content: Sendable
    #else
    associatedtype Content
    #endif
    /// Resources of one image, such as its depth, intermediate targets and
    /// uniforms. The view never lends them again while the GPU or the window
    /// uses them, so `draw` can write them at once.
    associatedtype Targets

    mutating func makeTargets(size: GPUViewSize, device: inout GPUViewDevice) throws -> Targets

    /// Record and submit one frame whose last pass draws `output`, a
    /// `.gpuViewOutput` target. The window blends encoded, premultiplied
    /// color. Pass translucent output through `encodeGPUViewOutput`, which the
    /// SDK ships in `BitmeadowGPUView.slangh` for Slang and `BitmeadowGPUView.h`
    /// for Metal. Opaque output needs no correction.
    mutating func draw(
        _ content: Content, targets: Targets, output: borrowing GPUTexture,
        device: inout GPUViewDevice) throws
}

/// One opportunity to supply content.
public struct GPUViewFrame {
    /// The presentation this frame aims at.
    public let time: FrameTime
    /// Seconds since the last update, or zero for the first after a rest. A
    /// stall is not clamped.
    public let elapsed: Double
    public let size: GPUViewSize
}

/// The content of a frame, and whether another should follow it.
public struct GPUViewUpdate<Content> {
    public var content: Content
    /// Whether to update again at the next opportunity. False lets the view
    /// rest until `setNeedsDraw()`, a new size or a new device.
    public var continues: Bool

    public init(_ content: Content, continues: Bool) {
        self.content = content
        self.continues = continues
    }
}

public enum GPUViewState {
    /// The view is not in a window that can show it yet.
    case waiting
    /// `prepare` is running.
    case preparing
    case ready
    /// Drawing stopped. `GPUView.retry()` starts over.
    case failed(any Error)
}

/// Shows what a `GPUViewRenderer` draws.
///
/// Keep it as a child of the view that owns the content and handles its input.
/// A hidden or resting view asks for no frames.
public final class GPUView<Renderer: GPUViewRenderer & ~Copyable>: View, ~Sendable {
    private typealias Lifecycle = GPUViewLifecycle<DeviceViewSession<Renderer>, GPUViewTarget>

    private let viewport = ExternalImageView()
    private var lifecycle: Lifecycle!
    private var laidOutSize: GPUViewSize?

    /// `prepare` creates the renderer on a worker, once the view reaches a
    /// window and again if it moves to one on another device.
    public init(
        shaders: GPUViewShaders,
        prepare: @escaping @Sendable (inout sending GPUViewDevice) throws -> sending Renderer
    ) {
        super.init()
        addSubview(viewport)
        lifecycle = Lifecycle(
            owner: self,
            host: { [weak viewport] in viewport?.gpuViewHost ?? .empty },
            prepare: { [weak self, weak viewport] target in
                self?.observeDevice()
                #if arch(wasm32)
                return DeviceViewSession(
                    target: target, shaders: shaders, prepare: prepare, viewport: viewport
                ) { [weak self] session, content, result in
                    self?.lifecycle.completed(session, content: content, result: result)
                }
                #else
                let prepared = try await prepareGPUView(
                    target: target, shaders: shaders, prepare: prepare)
                return DeviceViewSession(prepared, viewport: viewport)
                #endif
            })
    }

    isolated deinit {}

    /// Supplies the content for each opportunity. Nil draws nothing and rests.
    ///
    /// Opportunities continue while the GPU or the window is busy. The view
    /// then keeps only the newest content and draws it when it can.
    public var update: ((GPUViewFrame) -> GPUViewUpdate<Renderer.Content>?)? {
        didSet {
            guard let update else { return lifecycle.update = nil }
            lifecycle.update = { opportunity in
                update(
                    GPUViewFrame(
                        time: opportunity.time, elapsed: opportunity.elapsed,
                        size: GPUViewSize(opportunity.size))
                ).map { ($0.content, $0.continues) }
            }
        }
    }

    /// Ask for a frame. `update` runs at the next opportunity.
    public func setNeedsDraw() { lifecycle.setNeedsUpdate() }

    /// The view's size in backing pixels as last laid out, for turning a pointer
    /// location into the pixel it covers. Nil while the view has no area or its
    /// window has no backing scale.
    public var pixelSize: GPUViewSize? { viewport.pixelSize.map { GPUViewSize($0) } }

    public var state: GPUViewState { GPUViewState(lifecycle.phase) }

    /// Runs after each change of `state`. It may call `retry()`.
    public var stateDidChange: ((GPUViewState) -> Void)? {
        didSet {
            guard let stateDidChange else { return lifecycle.phaseDidChange = nil }
            lifecycle.phaseDidChange = { stateDidChange(GPUViewState($0)) }
        }
    }

    /// Receives the content of each frame handed to the window, for picking
    /// against what is on screen.
    public var didSubmit: ((Renderer.Content) -> Void)? {
        get { lifecycle.didSubmit }
        set { lifecycle.didSubmit = newValue }
    }

    /// Discard a failure and prepare again.
    public func retry() { lifecycle.retry() }

    public override func layout() {
        viewport.frame = bounds
        drawIfResized()
    }

    public override func viewDidChangeBackingScaleFactor() {
        super.viewDidChangeBackingScaleFactor()
        drawIfResized()
    }

    public override func retainedHierarchyWillDetach() {
        lifecycle.ownerWillDetach()
        super.retainedHierarchyWillDetach()
    }

    /// The service the view watches, which changes with its window.
    private weak var observed: AnyObject?

    private func observeDevice() {
        #if os(Windows)
        guard let service = viewport.sharedImageService, service !== observed else { return }
        observed = service
        service.whenDeviceChanges { [weak self, weak service] in
            guard let self, let service, observed === service else { return false }
            lifecycle.hostDeviceDidChange()
            return true
        }
        #elseif arch(wasm32)
        guard let service = viewport.webImageService, service !== observed else { return }
        observed = service
        service.whenDeviceIsLost { [weak self, weak service] in
            guard let self, let service, observed === service else { return false }
            lifecycle.hostDeviceDidChange()
            return true
        }
        #endif
    }

    /// Other layout leaves a resting view at rest.
    private func drawIfResized() {
        let size = pixelSize
        guard size != laidOutSize else { return }
        laidOutSize = size
        lifecycle.setNeedsUpdate()
    }
}

extension GPUViewState {
    fileprivate init(_ phase: GPUViewPhase) {
        switch phase {
        case .waiting: self = .waiting
        case .preparing: self = .preparing
        case .ready: self = .ready
        case .failed(let error): self = .failed(error)
        }
    }
}
