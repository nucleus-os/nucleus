// Builds a window, a popup, a subsurface, a layer surface, and a session
// lock with its lock surface, each surface with a
// swapchain on a device with the Khronos validation layer, then releases
// them and the desktop host in the order `NUCLEUS_RELEASE_ORDER` names. It
// prints one `released` line with what the validation layer and the
// compositor reported and exits 0 only when both reported nothing. A
// release that reached a destroyed parent would crash instead. With
// `NUCLEUS_FIXTURE_RENDERER=native` set the native renderer draws its
// surfaces, and it prints `native renderer`.

#if os(Linux)
import Foundation
import Glibc
import PaintingVulkan
import RendererVulkan
import Vulkan
import NucleusWindowClientContracts
import NucleusWindowClientHost
import WindowClientRender
import NucleusWindowClientWayland
import WaylandClient
import WaylandClientDispatch

@MainActor
final class Held {
    var host: NucleusDesktopHost?
    var window: NucleusDesktopWindow?
    var windowOutput: NucleusWindowClientRenderOutput?
    var popup: NucleusDesktopPopup?
    var popupOutput: NucleusWindowClientRenderOutput?
    var subsurface: NucleusDesktopSubsurface?
    var subsurfaceOutput: NucleusWindowClientRenderOutput?
    var layer: NucleusDesktopLayerSurface?
    var layerOutput: NucleusWindowClientRenderOutput?
    var lock: NucleusDesktopSessionLock?
    var lockSurface: NucleusDesktopSessionLockSurface?
    var lockOutput: NucleusWindowClientRenderOutput?
    /// The buffer that maps the window, which a popup's parent must be; it
    /// is not part of the release order.
    var mappingBuffer: WaylandProxy<WlBufferClient>?

    func release(_ name: Substring) -> Bool {
        switch name {
        case "host": host = nil
        case "window": window = nil
        case "windowOutput": windowOutput = nil
        case "popup": popup = nil
        case "popupOutput": popupOutput = nil
        case "subsurface": subsurface = nil
        case "subsurfaceOutput": subsurfaceOutput = nil
        case "layer": layer = nil
        case "layerOutput": layerOutput = nil
        case "lock": lock = nil
        case "lockSurface": lockSurface = nil
        case "lockOutput": lockOutput = nil
        default: return false
        }
        return true
    }
}

@MainActor
func fail(_ message: String) -> Never {
    print("release-fixture: \(message)")
    exit(2)
}

/// A host whose device the validation layer watches.
@MainActor
func makeHost() async -> NucleusDesktopHost? {
    guard let wake = NucleusDesktopRenderWakeSink() else { return nil }
    var composer: WindowComposer?
    if ProcessInfo.processInfo.environment["NUCLEUS_FIXTURE_RENDERER"] == "native" {
        composer = WindowComposer { gpu, driver in
            print("native renderer")
            return VulkanFrameComposer(gpu, driver)
        }
    }
    return await NucleusDesktopHost(
        configuration: .init(enableVulkanValidation: true), asyncRenderWakeSink: wake,
        composer: composer)
}

/// Build every object into `Held`, so nothing else holds them once this
/// returns.
@MainActor
func build() async -> (Held, NucleusDesktopConnection, VulkanValidationReport) {
    guard let host = await makeHost() else { fail("no desktop host") }
    let connection = host.wayland
    guard let validation = host.renderer.validation else {
        fail("the validation layer is not reporting")
    }
    let renderer = host.renderer
    func output(_ surface: WaylandProxy<WlSurfaceClient>, _ width: Int32, _ height: Int32)
        -> NucleusWindowClientRenderOutput
    {
        guard
            let output = renderer.addSurface(
                waylandSurface: surface, width: width, height: height, scale: 1,
                presentationContextID: 1)
        else { fail("no swapchain") }
        return output
    }

    let held = Held()
    do {
        let window = try host.createWindow(
            configuration: .init(title: "Release", applicationID: "org.nucleus.release"))
        _ = roundtrip(connection)
        held.mappingBuffer = try map(window.surface, on: connection, width: 320, height: 240)
        try window.setContentGeometry(width: 320, height: 240)
        _ = roundtrip(connection)
        let popup = try host.createPopup(
            parent: window,
            configuration: .init(
                width: 160, height: 80, anchorX: 0, anchorY: 0, anchorWidth: 20,
                anchorHeight: 20))
        let subsurface = try host.createSubsurface(parent: window)
        guard
            let layer = NucleusDesktopLayerSurface(
                client: connection,
                config: .init(
                    layer: .top, anchor: [.top, .left, .right], width: 0, height: 32,
                    exclusiveZone: 32, namespace: "release-fixture"),
                output: nil)
        else { fail("no layer surface") }
        _ = roundtrip(connection)
        // Releasing a held lock leaves the session locked; the compositor
        // keeps it until the client's connection ends.
        guard let lock = NucleusDesktopSessionLock(client: connection) else {
            fail("no session lock manager")
        }
        var locked = false
        lock.onLocked = { locked = true }
        lock.lockSession()
        for _ in 0..<2_000 where !locked {
            guard roundtrip(connection) == 0 else { fail("the compositor rejected the lock") }
            usleep(1_000)
        }
        guard locked, let lockedOutput = connection.outputs.values.first,
            let lockSurface = lock.lockSurface(for: lockedOutput)
        else { fail("the session never locked") }
        _ = roundtrip(connection)
        guard lockSurface.hasConfigure else { fail("the lock surface was never configured") }
        held.lock = lock
        held.lockSurface = lockSurface
        held.lockOutput = output(
            lockSurface.wlSurface, Int32(lockSurface.configuredWidth),
            Int32(lockSurface.configuredHeight))
        held.window = window
        held.windowOutput = output(window.surface, 320, 240)
        held.popup = popup
        held.popupOutput = output(popup.surface, 160, 80)
        held.subsurface = subsurface
        held.subsurfaceOutput = output(subsurface.surface, 64, 64)
        held.layer = layer
        held.layerOutput = output(layer.wlSurface, 320, 32)
    } catch {
        fail("could not build the surfaces: \(error)")
    }
    held.host = host
    return (held, connection, validation)
}

/// Attach a black `width` × `height` buffer to `surface` and commit, which
/// maps it.
@MainActor
func map(
    _ surface: WaylandProxy<WlSurfaceClient>, on connection: NucleusDesktopConnection,
    width: Int32, height: Int32
) throws -> WaylandProxy<WlBufferClient> {
    guard let shm = connection.shm else { fail("no wl_shm") }
    let size = width * height * 4
    let descriptor = unsafe memfd_create("release-fixture", UInt32(MFD_CLOEXEC))
    guard descriptor >= 0, ftruncate(descriptor, off_t(size)) == 0 else {
        fail("no shared memory")
    }
    let pool = try shm.createPool(fd: WaylandClientOwnedFileDescriptor(descriptor), size: size)
    let buffer = try pool.createBuffer(
        offset: 0, width: width, height: height, stride: width * 4, format: .xrgb8888)
    let presented = FrameDone()
    guard let permit = surface.presentationPermit else { fail("mapping without configure") }
    var callback: WaylandProxy<WlCallbackClient>?
    try surface.submit(permit, completion: { _ in }) { () throws(WaylandProxyError) in
        callback = try surface.frame()
        try callback?.installListener(presented)
        try surface.attach(buffer: buffer, x: 0, y: 0)
        try surface.damageBuffer(x: 0, y: 0, width: width, height: height)
    }
    defer { withExtendedLifetime(callback) {} }
    // The compositor maps the surface when it presents it.
    for _ in 0..<2_000 where !presented.fired {
        guard roundtrip(connection) == 0 else { fail("the compositor rejected the mapping") }
        usleep(1_000)
    }
    guard presented.fired else { fail("the compositor never presented the window") }
    return buffer
}

@MainActor
final class FrameDone: WlCallbackEvents {
    var fired = false
    func done(_ proxy: WaylandBorrowedProxy<WlCallbackClient>, callback_data: UInt32) {
        fired = true
    }
}

/// Process everything sent so far and return the connection's protocol
/// error, 0 when there is none.
@MainActor
func roundtrip(_ connection: NucleusDesktopConnection) -> Int32 {
    guard let barrier = try? connection.synchronize() else { return EIO }
    // This standalone fixture owns the pump. Bound its wait even if the
    // peer stops responding or keeps sending unrelated events.
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
        switch barrier.result {
        case .completed: return 0
        case .failed(let error): return error
        case .pending: break
        }
        var descriptor = pollfd(fd: connection.eventFD, events: Int16(POLLIN), revents: 0)
        let ready = unsafe poll(&descriptor, 1, 100)
        if ready < 0 {
            let error = errno
            if error == EINTR { continue }
            return error
        }
        if connection.dispatchEvents() < 0 {
            if case .failed(let error) = barrier.result { return error }
            return EIO
        }
    }
    return ETIMEDOUT
}

@MainActor
func run() async -> Int32 {
    if let role = ProcessInfo.processInfo.environment["NUCLEUS_RENDER_ROLE"] {
        if role == "sparse" { return await presentSparseEdits() }
        return await qualifyRendering(layer: role == "layer", still: role == "still")
    }
    guard let order = ProcessInfo.processInfo.environment["NUCLEUS_RELEASE_ORDER"] else {
        fail("NUCLEUS_RELEASE_ORDER is not set")
    }
    let (held, connection, validation) = await build()
    guard roundtrip(connection) == 0 else { fail("the compositor rejected the setup") }

    let termination = held.host?.renderer.termination
    for name in order.split(separator: ",") {
        guard held.release(name) else { fail("unknown object \(name)") }
    }
    await termination?.wait()
    let protocolError = roundtrip(connection)
    print(
        "released \(order) validation=\(validation.errorCount) protocol=\(protocolError)")
    return validation.errorCount == 0 && protocolError == 0 ? 0 : 1
}

NucleusDesktopHost.runMainLoop { await run() }
#endif
