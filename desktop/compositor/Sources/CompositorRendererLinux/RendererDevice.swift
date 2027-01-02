package import BitmeadowGraphics
import Glibc
import BitmeadowDiagnostics
import Drm
import CompositorDrmC
package import BitmeadowRendering
package import RenderModel
internal import Renderer
internal import RendererVulkan
internal import Vulkan
internal import VulkanC

/// A timing an output can be driven at.
package struct ConnectorMode: Sendable, Hashable, CustomStringConvertible {
    package var pixelWidth: UInt32
    package var pixelHeight: UInt32
    package var refreshMhz: Int32

    package init(pixelWidth: UInt32, pixelHeight: UInt32, refreshMhz: Int32) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshMhz = refreshMhz
    }

    package var description: String {
        "\(pixelWidth)x\(pixelHeight)@\(Double(refreshMhz) / 1_000)Hz"
    }
}

/// The timing an attachment drives its output at: one its connector lists,
/// or a generated one.
package enum OutputModeChoice: Sendable, Hashable, CustomStringConvertible {
    case listed(ConnectorMode)
    case custom(CVTTiming)

    /// The timing's size and the refresh it achieves.
    package var mode: ConnectorMode {
        switch self {
        case .listed(let mode): mode
        case .custom(let timing): timing.mode
        }
    }

    package var description: String {
        switch self {
        case .listed(let mode): mode.description
        case .custom(let timing): "custom \(timing.mode)"
        }
    }
}

/// One connected output's hardware facts, as an output backend proposes it.
package struct ConnectedOutput: Sendable, Equatable {
    package var topologyGeneration: UInt64
    package var id: UInt64
    /// The kernel's connector name: `DP-1`, `HDMI-A-1`, `eDP-1`.
    package var name: String
    package var make: String
    package var model: String
    package var serial: String
    /// What the display and its connector report about color.
    package var colorFacts: DisplayColorFacts
    /// The timing the output runs at unless one is chosen: the connector's
    /// preferred size at its highest listed refresh.
    package var preferredMode: ConnectorMode
    /// Every timing the connector lists, without duplicates, largest and
    /// fastest first.
    package var modes: [ConnectorMode]
    package var physicalWidthMM: Int32
    package var physicalHeightMM: Int32
    package var adaptiveSyncCapable: Bool
    package var crtcID: UInt32
    package var primaryPlaneID: UInt32
    package var cursorPlaneID: UInt32
    /// Whether the backend drives the output now under its last attachment.
    /// False once a session pause retired it or a resume left its kernel
    /// state unknown, so the output attaches again.
    package var driven: Bool

    package init(
        topologyGeneration: UInt64, id: UInt64, name: String, make: String = "",
        model: String = "", serial: String = "", colorFacts: DisplayColorFacts = .unreported,
        preferredMode: ConnectorMode, modes: [ConnectorMode]? = nil,
        physicalWidthMM: Int32, physicalHeightMM: Int32,
        adaptiveSyncCapable: Bool, crtcID: UInt32, primaryPlaneID: UInt32,
        cursorPlaneID: UInt32, driven: Bool
    ) {
        self.topologyGeneration = topologyGeneration
        self.id = id
        self.name = name
        self.make = make
        self.model = model
        self.serial = serial
        self.colorFacts = colorFacts
        self.preferredMode = preferredMode
        self.modes = modes ?? [preferredMode]
        self.physicalWidthMM = physicalWidthMM
        self.physicalHeightMM = physicalHeightMM
        self.adaptiveSyncCapable = adaptiveSyncCapable
        self.crtcID = crtcID
        self.primaryPlaneID = primaryPlaneID
        self.cursorPlaneID = cursorPlaneID
        self.driven = driven
    }
}

/// Every connected output, discovered without changing what is applied.
package struct OutputTopologyProposal: Sendable, Equatable {
    package let generation: UInt64
    package let outputs: [ConnectedOutput]

    package init(generation: UInt64, outputs: [ConnectedOutput]) {
        self.generation = generation
        self.outputs = outputs
    }
}

/// Why an output could not attach.
package enum OutputAttachFailure: Error, Sendable, Equatable, CustomStringConvertible {
    /// The session is paused or the device failed.
    case backendInactive
    /// The output is not part of the current topology proposal.
    case staleProposal
    /// The kernel refused the mode.
    case modeRejected
    /// The connector or CRTC lacks an atomic property presentation needs.
    case missingAtomicProperties
    /// The primary plane cannot wait on a render fence.
    case missingRenderFence
    /// No buffer layout is both scanned out by the plane and rendered to.
    case noScanoutFormat
    /// A scanout buffer could not be allocated.
    case scanoutAllocationFailed
    /// A previous binding's flip has not retired yet.
    case priorFlipPending
    /// HDR10 was asked for, but the connector cannot signal it or no
    /// ten-bit layout is both scanned out and rendered to.
    case hdrUnavailable(String)
    /// The output's display device, closed while it showed no display, could
    /// not be opened, or its GPU could not render for it.
    case displayUnavailable

    package var description: String {
        switch self {
        case .backendInactive: "the output backend is not active"
        case .displayUnavailable: "its display device could not be opened"
        case .staleProposal: "the output is not in the current topology proposal"
        case .modeRejected: "the kernel refused the mode"
        case .missingAtomicProperties: "required atomic properties are unavailable"
        case .missingRenderFence: "the primary plane lacks IN_FENCE_FD"
        case .noScanoutFormat: "no scanout format is also a render target"
        case .scanoutAllocationFailed: "scanout buffer allocation failed"
        case .priorFlipPending: "the previous binding's flip has not retired"
        case .hdrUnavailable(let reason): "HDR10 is unavailable: \(reason)"
        }
    }
}

/// Result of a nonblocking KMS lifetime transition. Draining is not an error:
/// whoever asked tries again after the kernel retired the outstanding
/// presentation state. This covers both an explicitly tracked page flip and an
/// atomic disable rejected with `EBUSY`.
package enum RendererRetirementResult: Sendable, Equatable {
    case complete
    case draining
    case failed
}

enum DrmBackendState {
    /// Outputs can attach, and none shows a frame before a topology was
    /// applied.
    case resuming
    case active
    /// The display gives up its outputs.
    case pausing
    case inactive

    var admitsPresentation: Bool { self == .active }
    var admitsChanges: Bool { self == .active || self == .resuming }
}

/// The DRM renderer's log: bring-up and topology facts at info, per-frame
/// steps at debug, recovered anomalies as warnings, failures as errors.
let rendererDrmLog = BitmeadowLogger(subsystem: "renderer-drm")

func rendererErrno() -> Int32 {
    unsafe __errno_location().pointee
}

func rendererMonotonicNowNs() -> UInt64 {
    var timestamp = timespec(tv_sec: 0, tv_nsec: 0)
    unsafe clock_gettime(CLOCK_MONOTONIC, &timestamp)
    return UInt64(timestamp.tv_sec)
        &* 1_000_000_000
        &+ UInt64(timestamp.tv_nsec)
}

func logScanout(_ message: String) {
    BitmeadowLogger(subsystem: "scanout").debug(message)
}

/// Where an output's scanout buffers come from.
enum ScanoutAllocation: Sendable {
    /// The renderer's GPU drives the display: buffers are allocated for
    /// scanout on the display device, in any layout both take, and clients'
    /// buffers can be scanned out directly.
    case native(GbmDeviceLifetime)
    /// A display device with no GPU of its own, such as a virtual display or a
    /// USB dock, shows copies of the renderer's frames: buffers are allocated
    /// linear on the render GPU and imported into the display device. Another
    /// GPU's display is never one; device resolution refuses it.
    case copied(render: GbmDeviceLifetime)
}

/// One display device the renderer's frames are scanned out on, as the
/// renderer's thread keeps it.
struct ScanoutDevice: Sendable {
    /// Where its outputs' scanout buffers come from.
    let allocation: ScanoutAllocation
    /// Its buffer handles.
    let gemHandles: GemHandleTable
    /// Which memory that a client allocated its driver can be trusted with.
    let clientStorage: ClientScanoutPolicy

    /// Whether it scans clients' buffers out: it is the renderer's GPU's own
    /// display device, and it can tell whether it reads a client's memory.
    var scansOutClients: Bool { !allocation.crossesDevices && clientStorage.takesClientBuffers }
}

/// A display device's primary node, open for the session.
package struct DisplayNode: Sendable {
    package let path: String
    package let fileDescriptor: Int32

    package init(path: String, fileDescriptor: Int32) {
        self.path = path
        self.fileDescriptor = fileDescriptor
    }
}

/// Why KMS presentation of a GPU's frames could not come up.
package enum DisplayBringUpFailure: Error, Equatable, CustomStringConvertible {
    /// No renderer came up on the render node.
    case noRenderer(renderNode: String)
    /// GBM is unavailable on the named device.
    case noGBM(device: String)
    case atomicModesettingUnavailable(device: String)
    /// The device could not establish its display clock contract.
    case unidentifiedDriver(device: String)
    case unsupportedDisplayDriver(device: String, driver: String)
    case incompatibleNvidiaTiming(device: String)
    /// The display device is not the render GPU's and imports no DMA-BUFs.
    case displayImportsNoBuffers(display: String, render: String)
    /// The display device is not the render GPU's, and the render GPU copies
    /// into no linear buffer, the one layout both devices share.
    case renderCopiesIntoNoLinearBuffer(display: String, render: String)
    /// The system has no thread left to give.
    case noThread
    /// udev cannot report the display devices that come, change and go.
    case noDeviceReports

    package var description: String {
        switch self {
        case .noThread: "the system has no thread left for the renderer and the display"
        case .noDeviceReports: "udev cannot report the display devices that come and go"
        case .noRenderer(let renderNode): "no renderer came up on \(renderNode)"
        case .noGBM(let device): "GBM is unavailable on \(device)"
        case .atomicModesettingUnavailable(let device): "\(device) refused atomic modesetting"
        case .unidentifiedDriver(let device): "cannot identify the DRM driver on \(device)"
        case .unsupportedDisplayDriver(let device, let driver):
            "\(device) uses the unsupported display driver \(driver)"
        case .incompatibleNvidiaTiming(let device):
            "\(device) requires readable NVIDIA CRTCs with consistent timing support. "
                + "Use stock nvidia-drm or the complete Bitmeadow display pair with vblank enabled."
        case .displayImportsNoBuffers(let display, let render):
            "\(display) imports no DMA-BUFs, so it cannot scan out frames rendered on \(render)"
        case .renderCopiesIntoNoLinearBuffer(let display, let render):
            "\(render) copies into no linear buffer, the only layout \(display) shares with it"
        }
    }
}

@MainActor
extension DRMScanoutPresenter {
    /// Bring up a renderer on each of `gpus`, the primary GPU first, and KMS
    /// presentation of its frames on each of its display devices, primary
    /// nodes the presenter adopts. Every renderer and display device runs on
    /// a thread of its own, and so does the probe that reads displays.
    /// `seat` names the session's seat, its display devices bring-up left
    /// closed, and how to open one once a display connects to it. `close`
    /// ends a node on the main actor, after the last object using it is
    /// released: once the device closed, once `end` returned and the
    /// presenter is gone, or when bring-up fails. Each display device is its
    /// renderer's GPU, or a device with no GPU of its own, which device
    /// resolution alone admits: each frame is then copied into a linear
    /// DMA-BUF the display device imports.
    ///
    /// `answers` carries what the renderers and the displays have to say.
    package static func create(
        gpus: [DisplayGPU], seat: SeatDisplays, enableValidation: Bool,
        resourceHost: SwiftResourceHost, asyncRenderWakeSink: any AsyncRenderWakeSink,
        answers: RenderAnswers, close: @escaping @Sendable (Int32) -> Void
    ) async throws(DisplayBringUpFailure) -> DRMScanoutPresenter {
        precondition(!gpus.isEmpty, "a presenter renders on at least one GPU")
        // Adopted at once, so each closes when bring-up fails.
        let devices = gpus.map { gpu in
            gpu.displays.map { DrmDeviceLifetime(adopting: $0.fileDescriptor, close: close) }
        }
        guard let prober = await ProbeOwner.start(named: "display-probe", { DisplayProbe() })
        else { throw .noThread }
        let settings = RendererSettings(
            enableValidation: enableValidation, resourceHost: resourceHost,
            asyncRenderWakeSink: asyncRenderWakeSink)
        var renderers: [PresentedRenderer] = []
        do throws(DisplayBringUpFailure) {
            for (place, gpu) in gpus.enumerated() {
                renderers.append(try await startRenderer(gpu, at: place, settings: settings))
            }
        } catch {
            for renderer in renderers { await renderer.owner.end() }
            await prober.end()
            throw error
        }
        let presenter = DRMScanoutPresenter(
            renderers: renderers, settings: settings, seat: seat, prober: prober,
            answers: answers, close: close)
        do throws(DisplayBringUpFailure) {
            for (place, gpu) in gpus.enumerated() {
                for (node, device) in zip(gpu.displays, devices[place]) {
                    try await presenter.join(device, path: node.path, renderer: place)
                }
            }
        } catch {
            await presenter.end()
            throw error
        }
        return presenter
    }

    /// Start the renderer of `gpu`, at `place` among the presenter's.
    static func startRenderer(
        _ gpu: DisplayGPU, at place: Int, settings: RendererSettings
    ) async throws(DisplayBringUpFailure) -> PresentedRenderer {
        let renderPath = gpu.renderPath
        let samplesLinearOnly = gpu.samplesLinearOnly
        let owner = try await RenderOwner.start(named: Self.rendererThreadName(place)) {
            () throws(DisplayBringUpFailure) in
            guard
                let renderer = CompositorRenderer.create(
                    renderNode: renderPath, enableValidation: settings.enableValidation,
                    samplesLinearOnly: samplesLinearOnly, resourceHost: settings.resourceHost,
                    asyncRenderWakeSink: settings.asyncRenderWakeSink)
            else { throw .noRenderer(renderNode: renderPath) }
            let frames = ScanoutRenderer(renderer: renderer)
            renderer.presenter = frames
            return frames
        }
        guard let owner, let identity = await owner.run({ $0.renderer.identity }) else {
            throw .noThread
        }
        rendererDrmLog.info("render device \(renderPath) ready: \(identity.description)")
        return PresentedRenderer(owner: owner, identity: identity, path: renderPath)
    }

    /// The name of the thread that draws the frames of the GPU at `place`:
    /// `render` for the primary GPU's. The kernel keeps 15 bytes of a
    /// thread's name and refuses a longer one.
    private static func rendererThreadName(_ place: Int) -> String {
        place == 0 ? "render" : "render\(place)"
    }
}

/// A GPU that renders for displays, and the display devices its frames show
/// on: its own, and any with no GPU of its own that copies from it.
package struct DisplayGPU: Sendable {
    /// Its render node.
    package let renderPath: String
    /// The display devices, its own first.
    package let displays: [DisplayNode]
    /// Whether it samples linear client buffers alone. A second device on
    /// one GPU stands in this way for a GPU of another vendor, which reads
    /// another vendor's tiling as linear alone.
    var samplesLinearOnly = false

    package init(renderPath: String, displays: [DisplayNode]) {
        self.renderPath = renderPath
        self.displays = displays
    }
}

extension ScanoutAllocation {
    /// How `renderer`, on the render node `renderPath`, shares buffers with the
    /// display device of `display` at `displayPath`.
    init(
        from renderer: CompositorRenderer, at renderPath: String,
        to display: GbmDeviceLifetime, at displayPath: String
    ) throws(DisplayBringUpFailure) {
        if display.drm.rendersOn(renderer.device) {
            self = .native(display)
            return
        }
        var prime: UInt64 = 0
        guard
            unsafe drmGetCap(display.drm.fileDescriptor, UInt64(DRM_CAP_PRIME), &prime) == 0,
            prime & UInt64(DRM_PRIME_CAP_IMPORT) != 0
        else { throw .displayImportsNoBuffers(display: displayPath, render: renderPath) }
        guard
            renderer.core.gpu.copyDestinationDmaBufFormats.contains(where: {
                $0.modifier == drmFormatModLinear
            })
        else { throw .renderCopiesIntoNoLinearBuffer(display: displayPath, render: renderPath) }
        guard let render = GbmDeviceLifetime(drm: renderer.device) else {
            throw .noGBM(device: renderPath)
        }
        self = .copied(render: render)
    }

    /// Whether scanout buffers cross from the render GPU to the display.
    var crossesDevices: Bool {
        if case .copied = self { true } else { false }
    }

    var name: String {
        switch self {
        case .native: "native"
        case .copied: "copy"
        }
    }
}

extension DrmDeviceLifetime {
    /// The `dev_t` of the node.
    var deviceID: UInt64? {
        var status = stat()
        guard unsafe fstat(fileDescriptor, &status) == 0 else { return nil }
        return UInt64(status.st_rdev)
    }

    /// Whether `render`, a render node, is this primary node's own GPU.
    func rendersOn(_ render: DrmDeviceLifetime) -> Bool {
        var renderStat = stat()
        guard unsafe fstat(render.fileDescriptor, &renderStat) == 0 else { return false }
        var device: drmDevicePtr?
        guard unsafe drmGetDevice2(fileDescriptor, 0, &device) == 0, let device = unsafe device
        else { return false }
        defer {
            var freed: drmDevicePtr? = unsafe device
            unsafe drmFreeDevice(&freed)
        }
        guard unsafe (device.pointee.available_nodes & (1 << DRM_NODE_RENDER)) != 0,
            let node = unsafe device.pointee.nodes[Int(DRM_NODE_RENDER)]
        else { return false }
        var ownStat = stat()
        return unsafe stat(node, &ownStat) == 0 && ownStat.st_rdev == renderStat.st_rdev
    }
}
