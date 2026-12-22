#if os(Windows)
import NucleusDiagnostics
import NucleusRendering
package import Renderer
import SkiaGraphiteBridge

/// The image one frame records into: a window's shared texture, during the
/// turn its presenter began for Graphite.
@safe package struct D3D12FrameTarget {
    let texture: nucleus.skia.DawnSharedTexture
}

/// The Direct3D 12 device a Windows renderer records on: Graphite over
/// Dawn. Presenters draw beside it on the same `ID3D12Device`.
///
/// It belongs to its core's owner, which serializes the C++ values.
@safe package final class D3D12RenderGPU: RenderDevice, GraphiteDrawing {
    package typealias FrameTarget = D3D12FrameTarget

    private(set) var dawn: nucleus.skia.DawnDevice
    /// Whether submissions report how long the GPU took over them.
    package var timesSubmissions = false
    package private(set) var graphiteContext: nucleus.skia.GraphiteContext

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

    deinit { waitForIdle() }

    /// Let go of a lost device, once its presenters are gone. A process has
    /// one `ID3D12Device` for each GPU: until nothing holds a removed one,
    /// opening the GPU again returns it instead of a working device.
    package func releaseLostDevice() {
        guard unsafe dawn.isValid() else { return }
        precondition(isDeviceLost, "only a lost device is released early")
        reportErrors()
        unsafe graphiteContext.reset()
        unsafe dawn.reset()
    }

    package func recreateGraphiteContext() -> Bool {
        unsafe graphiteContext = nucleus.skia.makeGraphiteDawnContext(dawn)
        return unsafe graphiteContext.isValid()
    }

    package var isDeviceLost: Bool { unsafe graphiteContext.isDeviceLost() }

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

    /// A Windows host shows no other process's surfaces, so nothing waits.
    package func submitOffscreen(
        _ recording: nucleus.skia.Recording, waitingOnClientSurfaces clientSurfaceIDs: [UInt64],
        submissionSerial: UInt64
    ) -> nucleus.skia.SubmissionResult {
        precondition(clientSurfaceIDs.isEmpty, "Direct3D 12 imports no client surfaces")
        defer { reportErrors() }
        return unsafe graphiteContext.submitAsync(
            recording, submissionSerial, timesSubmissions)
    }

    package func releaseResources(completedThrough completedSerial: UInt64) -> [UInt64] { [] }
    package func releaseAllClientResources() -> [UInt64] { [] }
}
#endif
