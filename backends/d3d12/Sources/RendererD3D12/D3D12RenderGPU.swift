#if os(Windows)
package import GPUD3D12
import NucleusDiagnostics
import NucleusRendering
import Renderer
import SkiaGraphiteBridge

/// The image one frame records into: a window's shared texture, during the
/// turn its presenter began for Graphite.
@safe package struct D3D12FrameTarget {
    let texture: nucleus.skia.DawnSharedTexture

    package init(texture: nucleus.skia.DawnSharedTexture) { unsafe self.texture = texture }
}

/// One frame an application lent a window: Graphite samples it once its
/// drawing completes, and the renderer returns it.
package typealias D3D12ClientImage = D3D12LentImage

/// The Direct3D 12 device a Windows renderer records on: Graphite over
/// Dawn. Presenters draw beside it on the same `ID3D12Device`.
///
/// It belongs to its core's owner, which serializes the C++ values.
@safe package final class D3D12RenderGPU: RenderDevice, GraphiteDrawing, GraphiteImageExchange {
    package typealias FrameTarget = D3D12FrameTarget
    package typealias ClientImage = D3D12ClientImage

    package private(set) var dawn: nucleus.skia.DawnDevice
    /// Whether submissions report how long the GPU took over them.
    package var timesSubmissions = false
    package private(set) var graphiteContext: nucleus.skia.GraphiteContext

    /// An application's texture as Dawn knows it. Importing one costs a
    /// driver call, and an application lends the same few in turn.
    @safe private final class Import {
        /// The `ID3D12Resource`, which the import keeps alive, so no other
        /// texture takes its address.
        let resource: UnsafeMutableRawPointer
        let texture: nucleus.skia.DawnSharedTexture
        init(_ resource: UnsafeMutableRawPointer, _ texture: nucleus.skia.DawnSharedTexture) {
            unsafe self.resource = resource
            unsafe self.texture = texture
        }
    }

    /// A loan Graphite may sample, from its import until the last
    /// submission that did completes.
    private struct Borrowed {
        let loan: D3D12LentImage
        let source: Import

        /// End Graphite's turn and return the texture.
        func giveBack() {
            _ = unsafe source.texture.endAccess()
            loan.giveBack()
        }
    }

    /// Each client surface's current content.
    private var borrowed: [UInt64: Borrowed] = [:]
    private var retired: [(serial: UInt64, clientSurfaceID: UInt64, image: Borrowed)] = []
    /// Each client surface's textures, the most recently shown last.
    private var imports: [UInt64: [Import]] = [:]
    /// As many textures as an application lends in turn. An older one, of
    /// before a resize, goes.
    private static let importsPerSurface = 3

    /// Opens the fastest Direct3D 12 GPU, or nil when none draws with
    /// Graphite. Compiled pipelines stay in `cacheDirectory` between runs;
    /// nil keeps them only while the device lives.
    package init?(cacheDirectory: String?) {
        let log = NucleusLogger(subsystem: "d3d12-device")
        var path: String?
        if let cacheDirectory {
            if PipelineCacheDirectory.make(cacheDirectory) {
                path = cacheDirectory + "/" + PipelineCacheDirectory.program + ".dawnpipelines"
            } else {
                log.warning("no pipeline cache: cannot create \(cacheDirectory)")
            }
        }
        let dawn =
            if let path {
                path.withCString { unsafe nucleus.skia.makeDawnDevice($0) }
            } else {
                unsafe nucleus.skia.makeDawnDevice(nil)
            }
        guard unsafe dawn.isValid() else {
            log.error("Dawn opened no Direct3D 12 hardware adapter")
            return nil
        }
        let context = unsafe nucleus.skia.makeGraphiteDawnContext(dawn)
        guard unsafe context.isValid() else {
            log.error("Graphite does not draw on the Direct3D 12 device")
            return nil
        }
        unsafe self.dawn = dawn
        unsafe graphiteContext = context
    }

    /// The adapter it draws on, by its locally unique identifier.
    package var adapterIdentifier: UInt64? {
        unsafe dawn.__d3d12DeviceUnsafe().map { unsafe D3D12Device.adapterIdentifier(of: $0) }
    }

    deinit {
        waitForIdle()
        _ = releaseAllClientResources()
    }

    /// Let go of a lost device, once its presenters are gone. A process has
    /// one `ID3D12Device` for each GPU: until nothing holds a removed one,
    /// opening the GPU again returns it instead of a working device.
    package func releaseLostDevice() {
        guard unsafe dawn.isValid() else { return }
        precondition(isDeviceLost, "only a lost device is released early")
        reportErrors()
        _ = releaseAllClientResources()
        unsafe graphiteContext.reset()
        unsafe dawn.reset()
    }

    package func recreateGraphiteContext() -> Bool {
        unsafe graphiteContext = nucleus.skia.makeGraphiteDawnContext(dawn)
        return unsafe graphiteContext.isValid()
    }

    package var isDeviceLost: Bool { unsafe graphiteContext.isDeviceLost() }

    package var memoryBytes: UInt64 {
        unsafe dawn.__d3d12DeviceUnsafe().flatMap { unsafe D3D12Device.memoryBudget(of: $0) } ?? 0
    }

    package var memoryAllocations: UInt32 { .max }

    package var sharesSystemMemory: Bool {
        unsafe dawn.__d3d12DeviceUnsafe().map { unsafe D3D12Device.sharesSystemMemory($0) }
            ?? false
    }

    package func waitForIdle() {
        unsafe dawn.waitForIdle()
        reportErrors()
    }

    /// Dawn drops the work its validation refuses, so what it says must not
    /// go unseen.
    private func reportErrors() {
        for error in unsafe dawn.takeErrors() {
            NucleusLogger(subsystem: "d3d12-device").error("Dawn: \(String(error))")
        }
    }

    // MARK: Frames

    package func makeSurface(
        for target: D3D12FrameTarget, recorder: nucleus.skia.Recorder
    ) -> nucleus.skia.Surface? {
        let surface = unsafe recorder.wrapSharedSurface(target.texture)
        return unsafe surface.isValid() ? surface : nil
    }

    package func submit(
        _ recording: nucleus.skia.Recording, into target: D3D12FrameTarget,
        surface: nucleus.skia.Surface, waitingOnClientSurfaces clientSurfaceIDs: [UInt64],
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult {
        unsafe submitOffscreen(
            recording, waitingOnClientSurfaces: clientSurfaceIDs,
            submissionSerial: submissionSerial)
    }

    package static var handsOverCopies: Bool { false }

    package func handOver(
        _ copy: nucleus.skia.Surface, recording: nucleus.skia.Recording,
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult {
        nucleus.skia.SubmissionResult()
    }

    /// An application's frames are waited for by the turn that began when
    /// they were imported, so no submission waits for them itself.
    package func submitOffscreen(
        _ recording: nucleus.skia.Recording, waitingOnClientSurfaces clientSurfaceIDs: [UInt64],
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult {
        precondition(clientSurfaceIDs.isEmpty, "a turn already waits for its content")
        defer { reportErrors() }
        return unsafe graphiteContext.submitAsync(
            recording, submissionSerial, timesSubmissions)
    }

    // MARK: Client surfaces

    package func hasPendingAcquire(forClientSurface clientSurfaceID: UInt64) -> Bool { false }

    package func importClientImage(
        _ image: D3D12LentImage, forClientSurface clientSurfaceID: UInt64,
        recorder: nucleus.skia.Recorder, retiringPreviousAt previousRetirementSerial: UInt64
    ) -> nucleus.skia.Image? {
        defer { reportErrors() }
        guard let source = unsafe source(of: image.resource, forClientSurface: clientSurfaceID)
        else { return nil }
        let ready = unsafe image.ready
        guard
            unsafe source.texture.beginAccess(.init(fence: ready.fence, value: ready.value))
        else { return nil }
        let wrapped = unsafe recorder.wrapSharedImage(source.texture)
        guard unsafe wrapped.isValid() else {
            _ = unsafe source.texture.endAccess()
            return nil
        }
        retireClientImage(forClientSurface: clientSurfaceID, at: previousRetirementSerial)
        borrowed[clientSurfaceID] = Borrowed(loan: image, source: source)
        return unsafe wrapped
    }

    /// The surface's import of `resource`, made on first use.
    private func source(
        of resource: UnsafeMutableRawPointer, forClientSurface clientSurfaceID: UInt64
    ) -> Import? {
        var known = imports.removeValue(forKey: clientSurfaceID) ?? []
        defer { imports[clientSurfaceID] = known }
        if let index = known.firstIndex(where: { unsafe $0.resource == resource }) {
            let source = known.remove(at: index)
            known.append(source)
            return source
        }
        let texture = unsafe dawn.importTexture(resource)
        guard unsafe texture.isValid() else { return nil }
        let source = unsafe Import(resource, texture)
        known.append(source)
        // A loan still out holds its own reference to a forgotten import.
        known.removeFirst(max(0, known.count - Self.importsPerSurface))
        return source
    }

    package func retireClientImage(
        forClientSurface clientSurfaceID: UInt64, at submissionSerial: UInt64
    ) {
        guard let image = borrowed.removeValue(forKey: clientSurfaceID) else { return }
        retired.append((submissionSerial, clientSurfaceID, image))
    }

    package func releaseClientSurface(_ clientSurfaceID: UInt64, at submissionSerial: UInt64) {
        retireClientImage(forClientSurface: clientSurfaceID, at: submissionSerial)
        imports[clientSurfaceID] = nil
    }

    func wrapClientSurfaces(for recorder: nucleus.skia.Recorder) -> [ClientSurfaceWrap] {
        borrowed.compactMap { id, image in
            let wrapped = unsafe recorder.wrapSharedImage(image.source.texture)
            guard unsafe wrapped.isValid() else { return nil }
            return unsafe ClientSurfaceWrap(
                clientSurfaceID: id, image: wrapped, width: Int32(image.loan.width),
                height: Int32(image.loan.height))
        }
    }

    /// Whether a replaced image still waits for the submission that sampled
    /// it last.
    package var hasRetiredClientImages: Bool { !retired.isEmpty }

    package func releaseResources(completedThrough completedSerial: UInt64) -> [UInt64] {
        var released: [UInt64] = []
        retired.removeAll { entry in
            guard
                ClientResourceRetirement(submissionSerial: entry.serial)
                    .isComplete(completedSubmissionSerial: completedSerial)
            else { return false }
            entry.image.giveBack()
            released.append(entry.clientSurfaceID)
            return true
        }
        return released
    }

    /// The caller has waited for the GPU, so nothing still samples them.
    package func releaseAllClientResources() -> [UInt64] {
        for entry in retired { entry.image.giveBack() }
        for image in borrowed.values { image.giveBack() }
        let released = retired.map(\.clientSurfaceID) + borrowed.keys
        retired.removeAll()
        borrowed.removeAll()
        imports.removeAll()
        return released
    }
}
#endif
