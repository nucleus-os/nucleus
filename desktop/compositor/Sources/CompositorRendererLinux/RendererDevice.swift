package import NucleusGraphics
import Glibc
import NucleusDiagnostics
import Drm
import CompositorDrmC
package import NucleusRendering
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

    package var description: String {
        switch self {
        case .backendInactive: "the output backend is not active"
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
let rendererDrmLog = NucleusLogger(subsystem: "renderer-drm")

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
    NucleusLogger(subsystem: "scanout").debug(message)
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

/// Why KMS presentation of a GPU's frames could not come up.
package enum DisplayBringUpFailure: Error, Equatable, CustomStringConvertible {
    /// No renderer came up on the render node.
    case noRenderer(renderNode: String)
    /// GBM is unavailable on the named device.
    case noGBM(device: String)
    /// The display device is not the render GPU's and imports no DMA-BUFs.
    case displayImportsNoBuffers(display: String, render: String)
    /// The display device is not the render GPU's, and the render GPU copies
    /// into no linear buffer, the one layout both devices share.
    case renderCopiesIntoNoLinearBuffer(display: String, render: String)
    /// The system has no thread left to give.
    case noThread

    package var description: String {
        switch self {
        case .noThread: "the system has no thread left for the renderer and the display"
        case .noRenderer(let renderNode): "no renderer came up on \(renderNode)"
        case .noGBM(let device): "GBM is unavailable on \(device)"
        case .displayImportsNoBuffers(let display, let render):
            "\(display) imports no DMA-BUFs, so it cannot scan out frames rendered on \(render)"
        case .renderCopiesIntoNoLinearBuffer(let display, let render):
            "\(render) copies into no linear buffer, the only layout \(display) shares with it"
        }
    }
}

@MainActor
extension DRMScanoutPresenter {
    /// Bring up a renderer on the render node `renderPath` and KMS presentation
    /// of its frames on the primary node `displayFd` at `displayPath`, which
    /// the presenter adopts, each on a thread of its own. `close` ends that
    /// node on the main actor, after the last object using it is released: once
    /// `end` returned and the presenter is gone, or when bring-up fails. The
    /// display device is the renderer's GPU, or a device with no GPU of its
    /// own, which device resolution alone admits: each frame is then copied
    /// into a linear DMA-BUF the display device imports.
    ///
    /// `answers` carries what the renderer and the display have to say.
    package static func create(
        renderPath: String, enableValidation: Bool, resourceHost: SwiftResourceHost,
        asyncRenderWakeSink: any AsyncRenderWakeSink, answers: RenderAnswers,
        displayPath: String, displayFd: Int32, close: @escaping @Sendable (Int32) -> Void
    ) async throws(DisplayBringUpFailure) -> DRMScanoutPresenter {
        let device = DrmDeviceLifetime(adopting: displayFd, close: close)
        // A renderer that fails to come up lets go of the device on its own
        // thread.
        defer { withExtendedLifetime(device) {} }
        let displayGbm = GbmDeviceLifetime(drm: device)
        let gemHandles = GemHandleTable(device: device)
        let policy = DisplayDriverPolicy(display: device)
        let renderer = try await RenderOwner.start(named: "nucleus-render") {
            () throws(DisplayBringUpFailure) in
            guard
                let renderer = CompositorRenderer.create(
                    renderNode: renderPath, enableValidation: enableValidation,
                    resourceHost: resourceHost, asyncRenderWakeSink: asyncRenderWakeSink)
            else { throw .noRenderer(renderNode: renderPath) }
            guard let displayGbm else { throw .noGBM(device: displayPath) }
            let frames = ScanoutRenderer(
                renderer: renderer,
                allocation: try ScanoutAllocation(
                    from: renderer, at: renderPath, to: displayGbm, at: displayPath),
                gemHandles: gemHandles, clientStorage: policy.storage)
            renderer.presenter = frames
            return frames
        }
        guard let renderer, let displayGbm,
            let (identity, allocation) = await renderer.run({
                ($0.renderer.identity, $0.allocation)
            })
        else { throw .noThread }
        let caps = DrmCapabilities.discover(fd: device.fileDescriptor)
        let display = await DisplayOwner.start(named: "nucleus-display") {
            DRMDisplayDevice(
                device: device, gbm: displayGbm, caps: caps, driverPolicy: policy)
        }
        guard let display else {
            await renderer.end()
            throw .noThread
        }
        rendererDrmLog.info(
            "display device ready scanout=\(allocation.name) "
                + "kernel_timestamp_monotonic=\(caps.timestampMonotonic)")
        return DRMScanoutPresenter(
            display: display, renderer: renderer, device: device, identity: identity,
            copiesFrames: allocation.crossesDevices, clientStorage: policy.storage,
            answers: answers)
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
