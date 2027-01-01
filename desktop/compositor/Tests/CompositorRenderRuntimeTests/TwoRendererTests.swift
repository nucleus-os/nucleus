import CompositorDrmC
import CompositorServer
internal import DmaBufLayout
import Drm
import FrameExecution
import Foundation
import Glibc
internal import BitmeadowRendering
internal import BitmeadowSynchronization
import RenderModel
import RendererVulkan
import Testing

@testable import CompositorRenderRuntime
@testable import CompositorRendererLinux
@testable import Renderer

// Two renderers on the lane's GPU stand in for two GPUs: each is a render
// core of its own, with its own device, and they share only DMA-BUFs. The
// second samples linear client buffers alone, as a discrete GPU reads an
// integrated GPU of another vendor. Each drives a virtual display of its own,
// the two side by side, and the desktop's render service reaches both.
@MainActor
@Suite(.serialized) struct TwoRendererTests {
    /// What the renderers and the displays say, heard in `serve`.
    let answers = RenderAnswers(wake: {})

    private static let side: UInt32 = 64
    /// The client surfaces: one shows DMA-BUFs, the other SHM images.
    private static let dmabufSurface: UInt32 = 7
    private static let shmSurface: UInt32 = 8
    /// The layer that shows a surface.
    private static let node: UInt64 = 1

    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private final class Flips {
        var count: [UInt64: Int] = [:]
    }

    private struct Fixture {
        let presenter: DRMScanoutPresenter
        let service: DesktopRenderService
        let store: RetainedTreeStore
        let resourceHost: SwiftResourceHost
        /// The first renderer's output, then the narrowed one's to its right.
        let outputs: [ConnectedOutput]
        /// Where the narrowed renderer's output starts.
        let boundary: Float
        /// Allocates clients' tiled buffers on the GPU.
        let gbm: GbmDeviceLifetime
        let flips: Flips
        /// The second renderer's display device and render node.
        let secondCard: String
        let secondRender: String
    }

    /// What a renderer imported and uploaded.
    private struct Held: Equatable, Sendable {
        var imports: UInt64
        var uploads: UInt64
    }

    private struct WakeSink: AsyncRenderWakeSink {
        nonisolated func signalRenderWork() {}
    }

    /// Records what became of a client's buffer, in order. Each renderer
    /// lets go on a thread of its own.
    private final class ReleaseLog: Sendable {
        private let names = Lock<[String]>([])
        var released: [String] { names.withLock { $0 } }

        func handler(_ name: String) -> @Sendable () -> Void {
            { [self] in names.withLock { $0.append(name) } }
        }
    }

    private func require<T>(_ value: T?, _ message: @autoclosure () -> String) throws -> T {
        guard let value else { throw Failure(description: message()) }
        return value
    }

    private func require(_ condition: Bool, _ message: @autoclosure () -> String) throws {
        guard condition else { throw Failure(description: message()) }
    }

    /// Run `body` on the two renderers and their displays, and end them
    /// however it ends. The second renderer reaches the GPU by another path,
    /// as a second GPU has a render node of its own. When `secondArrives`,
    /// the first renderer and its display come up alone, and the second's
    /// display device waits closed on the seat for a display to connect.
    private func withFixture(
        secondArrives: Bool = false, _ body: @MainActor (Fixture) async throws -> Void
    ) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let renderNode = environment["BITMEADOW_TEST_DRM_RENDER_NODE"], !renderNode.isEmpty
        else {
            try Test.cancel(
                "BITMEADOW_TEST_DRM_RENDER_NODE is not provisioned; the DRM lane runs only under Collider on a machine with a render node"
            )
        }
        let laneNode = try require(
            environment["BITMEADOW_TEST_DRM_DISPLAY_NODE"], "the lane provisions no virtual display"
        )
        let cards =
            (try? FileManager.default.contentsOfDirectory(atPath: "/sys/devices/faux/vkms/drm"))
            ?? []
        let card = try require(
            cards.first { $0.hasPrefix("card") },
            "vkms has no default device; tools/session-testing/install loads it with one")
        let secondCard = "/dev/dri/\(card)"
        let secondRender = try alias(of: renderNode)
        func open(_ path: String) throws -> DisplayNode {
            let descriptor = path.withCString { unsafe Glibc.open($0, O_RDWR | O_CLOEXEC) }
            try require(descriptor >= 0, "could not open \(path)")
            return DisplayNode(path: path, fileDescriptor: descriptor)
        }
        let first = DisplayGPU(renderPath: renderNode, displays: [try open(laneNode)])
        let gpus: [DisplayGPU]
        var closed: [ClosedDisplay] = []
        if secondArrives {
            gpus = [first]
            closed = [
                ClosedDisplay(path: secondCard, renderPath: secondRender, mayShowDisplays: false)
            ]
        } else {
            var narrowed = DisplayGPU(renderPath: secondRender, displays: [try open(secondCard)])
            narrowed.samplesLinearOnly = true
            gpus = [first, narrowed]
        }
        let seat = SeatDisplays(
            name: "seat0", closed: closed, takesArrivals: true, copyingGPU: secondRender,
            open: { path in path.withCString { unsafe Glibc.open($0, O_RDWR | O_CLOEXEC) } })
        let resourceHost = SwiftResourceHost()
        let presenter = try await DRMScanoutPresenter.create(
            gpus: gpus, seat: seat, enableValidation: true, resourceHost: resourceHost,
            asyncRenderWakeSink: WakeSink(), answers: answers, close: { _ = Glibc.close($0) })
        do {
            let fixture = try await attach(
                presenter, resourceHost: resourceHost, on: renderNode, second: secondCard,
                renderedBy: secondRender)
            try await body(fixture)
        } catch {
            _ = await end(presenter)
            throw error
        }
        #expect(await end(presenter) == .complete, "the virtual displays' outputs did not retire")
    }

    /// The path udev gives `renderNode` under /dev/dri/by-path, which names
    /// the same GPU.
    private func alias(of renderNode: String) throws -> String {
        let directory = "/dev/dri/by-path"
        let target = URL(fileURLWithPath: renderNode).resolvingSymlinksInPath().path
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        let alias = names.map { "\(directory)/\($0)" }.first {
            $0.hasSuffix("-render")
                && URL(fileURLWithPath: $0).resolvingSymlinksInPath().path == target
        }
        return try require(alias, "udev names \(renderNode) by no path under \(directory)")
    }

    /// Put each open display device's output beside the one before and show
    /// one layer.
    private func attach(
        _ presenter: DRMScanoutPresenter, resourceHost: SwiftResourceHost,
        on renderNode: String, second secondCard: String, renderedBy secondRender: String
    ) async throws -> Fixture {
        let devices = presenter.displays.keys.sorted()
        try require(
            presenter.renderDevices.keys.sorted() == devices, "a renderer for each GPU came up")
        let proposal = try require(
            await presenter.proposeTopology(), "the virtual displays proposed no topology")
        var outputs: [ConnectedOutput] = []
        var x = 0.0
        for device in devices {
            let output = try require(
                proposal.outputs.first { DeviceConnector(outputID: $0.id).device == device },
                "display device \(device) has no output")
            try await presenter.attach(output, Self.attachment(of: output, at: x))
            outputs.append(output)
            x += Double(output.preferredMode.pixelWidth)
        }
        presenter.commitTopology(
            generation: proposal.generation, appliedOutputIDs: Set(outputs.map(\.id)))
        #expect(outputs.map { presenter.rendererPlace(of: $0.id) } == devices)

        let flips = Flips()
        presenter.onOutputFlipped = { flips.count[$0.outputID, default: 0] += 1 }
        let store = RetainedTreeStore(resourceHost: resourceHost)
        var layer = LayerCreated(
            nodeId: Self.node, kind: .container, position: Point2D(x: 0, y: 0),
            anchorPoint: Point2D(x: 0, y: 0),
            bounds: Bounds(w: Float(Self.side), h: Float(Self.side)))
        layer.initialContent = .external(ClientSurfaceID(raw: Self.dmabufSurface))
        var created = Transaction(contextId: compositorContextId)
        created.created = [layer]
        created.inserted = [LayerInserted(nodeId: Self.node, parentId: 0, index: 0)]
        try store.ingest(created).get()
        let gbm = try require(
            DrmDeviceLifetime(openingNode: renderNode).flatMap(GbmDeviceLifetime.init),
            "GBM rejected \(renderNode)")
        return Fixture(
            presenter: presenter,
            service: DesktopRenderService(requests: presenter, answers: answers),
            store: store, resourceHost: resourceHost, outputs: outputs,
            boundary: Float(outputs[0].preferredMode.pixelWidth), gbm: gbm, flips: flips,
            secondCard: secondCard, secondRender: secondRender)
    }

    /// `output` at its preferred mode, `x` from the left.
    private static func attachment(of output: ConnectedOutput, at x: Double) -> OutputAttachment {
        let mode = output.preferredMode
        return OutputAttachment(
            mode: .listed(mode), logicalX: x, logicalY: 0, logicalWidth: Double(mode.pixelWidth),
            logicalHeight: Double(mode.pixelHeight), fractionalScale: 1, adaptiveSync: nil,
            color: .sRGBDefault)
    }

    /// Reconcile as the desktop does once a device changed: read the
    /// devices, retire every output but `kept`, whether it left or the
    /// desktop turns it off, apply `kept` and close the display devices left
    /// empty.
    private func reconcile(_ fixture: Fixture, keeping kept: [ConnectedOutput]) async throws {
        let proposal = try require(
            await fixture.presenter.proposeTopology(), "the displays proposed no topology")
        let retiring = Set(fixture.presenter.bindingGenerations.keys)
            .subtracting(kept.map(\.id))
        #expect(await fixture.presenter.retireOutputs(retiring) == .complete)
        fixture.presenter.commitTopology(
            generation: proposal.generation, appliedOutputIDs: Set(kept.map(\.id)))
        await fixture.presenter.closeEmptyDisplays()
    }

    /// Pause the session with a frame of each output on its way.
    private func pause(_ fixture: Fixture) throws {
        let publication = try require(
            fixture.store.publishScene(), "the store had no room for the scene")
        for output in fixture.outputs {
            let generation = try require(
                fixture.presenter.bindingGenerations[output.id], "the output has no binding")
            fixture.presenter.renderOutput(
                output.id, generation: generation, requestID: 1, targetNs: 0,
                publication: publication, colorAdjustment: .init(), cursor: nil, scanout: nil
            ) { _ in }
        }
        var paused: RendererRetirementResult?
        fixture.presenter.suspend { paused = $0 }
        serve { paused != nil }
        try require(paused == .complete, "the session did not pause")
    }

    /// Attach those of the fixture's displays that are proposed, side by side,
    /// as the desktop does once the session resumed, and close the display
    /// devices left empty.
    private func attachProposed(_ fixture: Fixture) async throws -> [ConnectedOutput] {
        let proposal = try require(
            await fixture.presenter.proposeTopology(), "the displays proposed no topology")
        let proposed = proposal.outputs.filter { output in
            fixture.outputs.contains { $0.id == output.id }
        }
        for output in proposed where !output.driven {
            let x = output.id == fixture.outputs[0].id ? 0 : Double(fixture.boundary)
            try await fixture.presenter.attach(output, Self.attachment(of: output, at: x))
        }
        fixture.presenter.commitTopology(
            generation: proposal.generation, appliedOutputIDs: Set(proposed.map(\.id)))
        await fixture.presenter.closeEmptyDisplays()
        return proposed
    }

    /// A descriptor of a device that is gone, which answers as a display
    /// device that is gone does: ENODEV, whatever it is asked. It names an
    /// input device made and removed here, on a test seat.
    private func goneDescriptor() async throws -> Int32 {
        let uinput = unsafe open("/dev/uinput", O_WRONLY | O_CLOEXEC)
        try require(uinput >= 0, "could not open /dev/uinput")
        defer { close(uinput) }
        // struct uinput_setup: its ID, then its name.
        var setup = [UInt8](repeating: 0, count: 92)
        setup.replaceSubrange(8..., with: Array("bitmeadow-test-1-gone".utf8))
        setup += [UInt8](repeating: 0, count: 92 - setup.count)
        var name = [UInt8](repeating: 0, count: 64)
        // UI_SET_EVBIT of EV_KEY, UI_SET_KEYBIT of KEY_UNKNOWN,
        // UI_DEV_SETUP, UI_DEV_CREATE and UI_GET_SYSNAME.
        try require(
            ioctl(uinput, 0x4004_5564, Int32(1)) == 0 && ioctl(uinput, 0x4004_5565, Int32(240)) == 0
                && setup.withUnsafeMutableBytes {
                    unsafe ioctl(uinput, 0x405c_5503, $0.baseAddress!) == 0
                }
                && ioctl(uinput, 0x5501) == 0
                && name.withUnsafeMutableBytes {
                    unsafe ioctl(uinput, 0x8040_552c, $0.baseAddress!) >= 0
                }, "could not make an input device")
        let directory =
            "/sys/devices/virtual/input/" + String(decoding: name.prefix { $0 != 0 }, as: UTF8.self)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            let event = try? FileManager.default.contentsOfDirectory(atPath: directory)
                .first { $0.hasPrefix("event") }
            if let event {
                let descriptor = unsafe open("/dev/input/\(event)", O_RDONLY | O_CLOEXEC)
                if descriptor >= 0 {
                    _ = ioctl(uinput, 0x5502)  // UI_DEV_DESTROY
                    return descriptor
                }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure(description: "the input device never opened")
    }

    /// Retire the outputs and end every thread, so the devices close with
    /// the presenter and the next test can drive them.
    private func end(_ presenter: DRMScanoutPresenter) async -> RendererRetirementResult? {
        var result: RendererRetirementResult?
        presenter.suspend { result = $0 }
        serve { result != nil }
        await presenter.end()
        answers.deliver()
        return result
    }

    /// Hear the renderers' and the displays' answers until `done`, as the
    /// session's loop does.
    private func serve(until done: () -> Bool) {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !done(), ContinuousClock.now < deadline {
            answers.deliver()
            usleep(1_000)
        }
    }

    /// Run `work` with the renderer at `place`, on its thread and after
    /// everything asked of it before.
    private func onRenderer<Answer: Sendable>(
        at place: Int, of fixture: Fixture, _ work: @Sendable (ScanoutRenderer) -> Answer
    ) async throws -> Answer {
        try require(
            await fixture.presenter.renderers[place]?.owner.run(work), "the renderer ended")
    }

    /// Draw a frame on each of `outputs`, every output of the fixture when
    /// nil, and wait for each that drew something new to flip. Returns, by
    /// output, the DMA-BUF surface's content the frame read: nil where it
    /// read none.
    @discardableResult
    private func draw(_ fixture: Fixture, outputs: [ConnectedOutput]? = nil) throws -> [UInt64?] {
        var read: [UInt64?] = []
        for output in outputs ?? fixture.outputs {
            let publication = try require(
                fixture.store.publishScene(), "the store had no room for the scene")
            let generation = try require(
                fixture.presenter.bindingGenerations[output.id], "the output has no binding")
            var result: OutputRenderResult?
            let before = fixture.flips.count[output.id, default: 0]
            fixture.presenter.renderOutput(
                output.id, generation: generation, requestID: 1, targetNs: 0,
                publication: publication, colorAdjustment: .init(), cursor: nil, scanout: nil
            ) { result = $0 }
            serve { result != nil }
            let reply = try require(result, "the output's frame had no reply")
            read.append(
                reply.accepted?.contributions.first {
                    $0.clientSurfaceID == UInt64(Self.dmabufSurface)
                }?.content)
            guard reply.outcome == .submitted else { continue }
            serve { fixture.flips.count[output.id, default: 0] > before }
            try require(
                fixture.flips.count[output.id, default: 0] > before, "the frame did not flip")
        }
        return read
    }

    /// Move the layer to `x` and show `surface` on it, changed whole, as a
    /// client's commit does.
    private func show(_ surface: UInt32, at x: Float, in fixture: Fixture) throws {
        var update = LayerPropertyUpdate(nodeId: Self.node)
        update.position = Point2D(x: x, y: 0)
        update.content = .external(ClientSurfaceID(raw: surface))
        update.contentDamage = [RenderRect(x: 0, y: 0, w: Float(Self.side), h: Float(Self.side))]
        var transaction = Transaction(contextId: compositorContextId)
        transaction.propertyUpdates = [update]
        try fixture.store.ingest(transaction).get()
    }

    /// Where the layer shows on the first renderer's output alone, on both,
    /// and on the narrowed one's alone.
    private static let onFirst: Float = 0
    private static func spanning(_ fixture: Fixture) -> Float {
        fixture.boundary - Float(side) / 2
    }
    private static func onNarrowed(_ fixture: Fixture) -> Float { fixture.boundary + 8 }

    /// What each renderer at `places` imported and uploaded so far.
    private func holdings(_ fixture: Fixture, at places: [Int] = [0, 1]) async throws -> [Held] {
        var held: [Held] = []
        for place in places {
            held.append(
                try await onRenderer(at: place, of: fixture) { frames in
                    Held(
                        imports: frames.renderer.clientImports.imports,
                        uploads: frames.renderer.core.clientUploadStats.uploaded)
                })
        }
        return held
    }

    /// The layouts of `fixture`'s first renderer samples that are tiled.
    private func tiledLayouts(_ fixture: Fixture) throws -> [UInt64] {
        let first = try require(fixture.presenter.renderDevices[0], "no first renderer")
        let tiled = first.sampledFormats.filter {
            $0.format == DrmFourcc.argb8888 && $0.modifier != drmFormatModLinear
        }.map(\.modifier)
        try require(!tiled.isEmpty, "the GPU samples no tiled layout")
        return tiled
    }

    /// A client's linear buffer, which the first renderer's device exports,
    /// its layout named `named` when given. `kept` keeps its storage.
    private func linear(
        named: UInt64? = nil, in fixture: Fixture, keeping kept: inout [AnyObject]
    ) async throws -> RenderDmabuf {
        let side = Self.side
        let allocated = try await onRenderer(at: 0, of: fixture) { frames in
            ExportedDmaBufImage.allocate(
                device: frames.renderer.core.gpu.device, width: side, height: side,
                drmFormat: DrmFourcc.argb8888, modifiers: [drmFormatModLinear]
            )?.exported
        }
        let image = try require(allocated, "the GPU exported no linear buffer")
        kept.append(image)
        let plane = try require(image.planes.first, "the buffer has no plane")
        try require(image.planes.count == 1, "the buffer has several planes")
        let descriptor = fcntl(image.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        try require(descriptor >= 0, "could not duplicate the buffer's descriptor")
        return Self.dmabuf(
            descriptor, modifier: named ?? image.modifier, offset: UInt32(plane.offset),
            stride: UInt32(plane.rowPitch), traceID: UInt64(kept.count))
    }

    /// A client's buffer in one of the tiled `modifiers`, which GBM
    /// allocates. `kept` keeps its storage.
    private func tiled(
        _ modifiers: [UInt64], in fixture: Fixture, keeping kept: inout [AnyObject]
    ) throws -> RenderDmabuf {
        let side = Self.side
        let allocated = unsafe fixture.gbm.makeBuffer { device in
            modifiers.withUnsafeBufferPointer { mods in
                unsafe gbm_bo_create_with_modifiers2(
                    device, side, side, DrmFourcc.argb8888, mods.baseAddress,
                    UInt32(mods.count), GBM_BO_USE_RENDERING.rawValue)
            }
        }
        let buffer = try require(allocated, "GBM allocated no buffer in \(modifiers)")
        kept.append(buffer)
        let bo = unsafe buffer.handle
        try require(unsafe gbm_bo_get_plane_count(bo) == 1, "the buffer has several planes")
        let descriptor = unsafe gbm_bo_get_fd(bo)
        try require(descriptor >= 0, "the buffer exported no DMA-BUF")
        let modifier = unsafe gbm_bo_get_modifier(bo)
        let offset = unsafe gbm_bo_get_offset(bo, 0)
        let stride = unsafe gbm_bo_get_stride_for_plane(bo, 0)
        return Self.dmabuf(
            descriptor, modifier: modifier, offset: offset, stride: stride,
            traceID: UInt64(kept.count))
    }

    /// A one-plane client buffer of `descriptor`, which it adopts.
    private static func dmabuf(
        _ descriptor: Int32, modifier: UInt64, offset: UInt32, stride: UInt32, traceID: UInt64
    ) -> RenderDmabuf {
        RenderDmabuf(
            width: side, height: side, drmFormat: DrmFourcc.argb8888, modifier: modifier,
            planes: [
                RenderDmabufPlane(
                    descriptor: RenderDescriptor(adopting: descriptor), offset: offset,
                    stride: stride)
            ],
            client: 1, traceID: traceID)
    }

    /// Attach `buffer` to the DMA-BUF surface as its content `content`,
    /// shown at `x`. The log hears the attachment refused and retired.
    private func attach(
        _ buffer: RenderDmabuf, content: UInt64, at x: Float, in fixture: Fixture
    ) throws -> ReleaseLog {
        let log = ReleaseLog()
        let (refused, retired) = (log.handler("refused"), log.handler("retired"))
        fixture.service.importDmabuf(
            RenderDmabufImport(
                clientSurfaceID: Self.dmabufSurface, buffer: buffer, content: content,
                acquireFence: nil, traceUse: content),
            refused: { refused() }, retired: { retired() })
        try show(Self.dmabufSurface, at: x, in: fixture)
        return log
    }

    /// Send the SHM surface an image as its content `content`, shown at `x`.
    @discardableResult
    private func upload(content: UInt64, at x: Float, in fixture: Fixture) throws -> ClientUpload {
        let side = Int(Self.side)
        var granted: (any ClientStaging)??
        fixture.service.requestClientStaging(byteCount: side * side * 4) { granted = .some($0) }
        serve { granted != nil }
        let staging = try require(granted ?? nil, "the renderer granted no staging")
        let upload = try require(
            ClientUpload(
                staging: staging, width: side, height: side, stride: side * 4,
                format: .premultipliedBGRA, rows: nil, lease: nil, receipt: ClientUploadReceipt()),
            "could not describe the upload")
        fixture.service.importShm(Self.shmSurface, upload: upload, content: content)
        try show(Self.shmSurface, at: x, in: fixture)
        return upload
    }

    /// Each renderer imports a buffer when its own outputs show it, and
    /// uploads an image when its own outputs show it: a surface that moves
    /// or spans both outputs is held by each renderer that shows it, and
    /// each buffer goes back to its client once, after the last renderer let
    /// go. The narrowed renderer shows nothing of a tiled buffer, which the
    /// other imports alone.
    @Test func gpuDRM_eachRendererHoldsWhatItsOwnOutputsShow() async throws {
        try await withFixture { fixture in
            let narrowed = try require(fixture.presenter.renderDevices[1], "no narrowed renderer")
                .sampledFormats
            #expect(!narrowed.isEmpty && narrowed.allSatisfy { $0.modifier == drmFormatModLinear })
            let tiledLayouts = try tiledLayouts(fixture)
            var kept: [AnyObject] = []
            defer { withExtendedLifetime(kept) {} }
            var held = try await holdings(fixture)
            /// Each renderer's imports and uploads since the last check.
            @MainActor func added() async throws -> [Held] {
                let now = try await holdings(fixture)
                defer { held = now }
                return zip(now, held).map {
                    Held(imports: $0.imports - $1.imports, uploads: $0.uploads - $1.uploads)
                }
            }
            let none = Held(imports: 0, uploads: 0)
            let imported = Held(imports: 1, uploads: 0)
            let uploaded = Held(imports: 0, uploads: 1)
            let narrowedX = Self.onNarrowed(fixture)
            let spanningX = Self.spanning(fixture)

            // A linear buffer on the first output alone: its renderer
            // imports it.
            let linear1 = try attach(
                try await linear(in: fixture, keeping: &kept), content: 1, at: Self.onFirst,
                in: fixture)
            try draw(fixture)
            #expect(try await added() == [imported, none])
            // Spanning both outputs, the narrowed renderer imports it too,
            // and each takes a picture of its own for a snapshot shown on
            // both.
            try show(Self.dmabufSurface, at: spanningX, in: fixture)
            try draw(fixture)
            #expect(try await added() == [none, imported])
            let snapshots = fixture.resourceHost.snapshots
            let snapshot = snapshots.reserve()
            var failed = false
            fixture.service.captureSurfaceSnapshot(
                snapshot, of: Self.dmabufSurface, shownOn: Set(fixture.outputs.map(\.id))
            ) { failed = true }
            var pictures: [Bool] = []
            for place in 0..<2 {
                pictures.append(
                    try await onRenderer(at: place, of: fixture) { frames in
                        frames.renderer.core.frameDriver.map {
                            snapshots.resolve(snapshot, in: $0.retiredSnapshots) != nil
                        } ?? false
                    })
            }
            answers.deliver()
            #expect(pictures == [true, true])
            #expect(!failed)
            snapshots.release(snapshot)
            // Moved onto the narrowed renderer's output, the next buffer is
            // its alone, and the first goes back once both let go.
            try show(Self.dmabufSurface, at: narrowedX, in: fixture)
            try draw(fixture)
            let linear2 = try attach(
                try await linear(in: fixture, keeping: &kept), content: 2, at: narrowedX,
                in: fixture)
            try draw(fixture)
            #expect(try await added() == [none, imported])
            serve { linear1.released == ["retired"] }
            #expect(linear1.released == ["retired"])
            let linear3 = try attach(
                try await linear(in: fixture, keeping: &kept), content: 3, at: narrowedX,
                in: fixture)
            try draw(fixture)
            #expect(try await added() == [none, imported])
            serve { linear2.released == ["retired"] }
            #expect(linear2.released == ["retired"])

            // A tiled buffer spanning both: the first renderer imports it,
            // and the narrowed one, which samples no tiling, shows nothing
            // of it.
            try show(Self.dmabufSurface, at: spanningX, in: fixture)
            try draw(fixture)
            #expect(try await added() == [imported, none])
            let tiled1 = try attach(
                try tiled(tiledLayouts, in: fixture, keeping: &kept), content: 4, at: spanningX,
                in: fixture)
            try draw(fixture)
            #expect(try await added() == [imported, none])
            serve { linear3.released == ["retired"] }
            #expect(linear3.released == ["retired"])
            // On the narrowed output alone, nothing imports the next one
            // until the surface moves back to the first output.
            try show(Self.dmabufSurface, at: narrowedX, in: fixture)
            try draw(fixture)
            let tiled2 = try attach(
                try tiled(tiledLayouts, in: fixture, keeping: &kept), content: 5, at: narrowedX,
                in: fixture)
            try draw(fixture)
            #expect(try await added() == [none, none])
            serve { tiled1.released == ["retired"] }
            #expect(tiled1.released == ["retired"])
            try show(Self.dmabufSurface, at: Self.onFirst, in: fixture)
            try draw(fixture)
            #expect(try await added() == [imported, none])
            fixture.service.releaseClientSurface(Self.dmabufSurface)
            _ = try await holdings(fixture)
            serve { tiled2.released == ["retired"] }
            #expect(tiled2.released == ["retired"])

            // SHM images upload where they show, on each renderer that
            // shows them.
            try upload(content: 1, at: Self.onFirst, in: fixture)
            try draw(fixture)
            #expect(try await added() == [uploaded, none])
            try show(Self.shmSurface, at: spanningX, in: fixture)
            try draw(fixture)
            #expect(try await added() == [none, uploaded])
            try show(Self.shmSurface, at: narrowedX, in: fixture)
            try draw(fixture)
            try upload(content: 2, at: narrowedX, in: fixture)
            try draw(fixture)
            #expect(try await added() == [none, uploaded])

            for place in 0..<2 {
                let errors = try await onRenderer(at: place, of: fixture) { frames in
                    frames.renderer.core.gpu.device.instance.validation?.errorCount
                }
                #expect(errors == 0, "renderer \(place) broke Vulkan's rules")
            }
        }
    }

    /// A surface whose tiled buffer the narrowed renderer does not sample
    /// shows there the image the first renderer carried, its client idle,
    /// until a buffer the narrowed renderer samples replaces it. An image
    /// older than what the surface shows there is dropped.
    @Test func gpuDRM_aCarriedImageShowsUntilAnImportableCommit() async throws {
        try await withFixture { fixture in
            var kept: [AnyObject] = []
            defer { withExtendedLifetime(kept) {} }
            let tiledLayouts = try tiledLayouts(fixture)
            let narrowedX = Self.onNarrowed(fixture)
            let surface = Self.dmabufSurface
            @MainActor func carry(_ buffer: RenderDmabuf, content: UInt64) {
                fixture.service.carryDmabuf(
                    surface,
                    layout: RenderDmabufFormat(format: buffer.drmFormat, modifier: buffer.modifier),
                    content: content, from: [0, 1], to: [1])
            }
            /// Let the first renderer copy, and the narrowed one hear of it.
            @MainActor func settle() async throws {
                _ = try await holdings(fixture)
                answers.deliver()
                _ = try await holdings(fixture)
            }

            let tiled1 = try tiled(tiledLayouts, in: fixture, keeping: &kept)
            let log1 = try attach(tiled1, content: 1, at: Self.onFirst, in: fixture)
            #expect(try draw(fixture) == [1, nil])
            // On the narrowed output alone, the surface shows nothing until
            // the first renderer carries its image, and then that image.
            try show(surface, at: narrowedX, in: fixture)
            #expect(try draw(fixture) == [nil, nil])
            carry(tiled1, content: 1)
            try await settle()
            try show(surface, at: narrowedX, in: fixture)
            #expect(try draw(fixture) == [nil, 1])
            #expect(log1.released.isEmpty, "the client's buffer went back while it showed")

            // A buffer the narrowed renderer samples replaces the image, and
            // the tiled one goes back.
            let linear2 = try attach(
                try await linear(in: fixture, keeping: &kept), content: 2, at: narrowedX,
                in: fixture)
            #expect(try draw(fixture) == [nil, 2])
            serve { log1.released == ["retired"] }
            #expect(log1.released == ["retired"])

            // A tiled commit leaves it blank there again. An image carried
            // of it arrives only after the client's next buffer, which the
            // narrowed renderer samples, so it is dropped.
            let tiled3 = try tiled(tiledLayouts, in: fixture, keeping: &kept)
            let log3 = try attach(tiled3, content: 3, at: narrowedX, in: fixture)
            #expect(try draw(fixture) == [nil, nil])
            serve { linear2.released == ["retired"] }
            carry(tiled3, content: 3)
            _ = try await holdings(fixture)
            _ = try attach(
                try await linear(in: fixture, keeping: &kept), content: 4, at: narrowedX,
                in: fixture)
            try await settle()
            #expect(try draw(fixture) == [nil, 4])
            serve { log3.released == ["retired"] }
            #expect(log3.released == ["retired"])

            for place in 0..<2 {
                let errors = try await onRenderer(at: place, of: fixture) { frames in
                    frames.renderer.core.gpu.device.instance.validation?.errorCount
                }
                #expect(errors == 0, "renderer \(place) broke Vulkan's rules")
            }
        }
    }

    /// A buffer goes to the renderers that sample its layout: a probe tries
    /// them in turn, and one no renderer samples is refused at once.
    @Test func gpuDRM_aBufferNoRendererSamplesIsRefused() async throws {
        try await withFixture { fixture in
            var kept: [AnyObject] = []
            defer { withExtendedLifetime(kept) {} }
            @MainActor func probe(_ buffer: RenderDmabuf) -> Bool? {
                var answer: Bool?
                fixture.service.probeDmabuf(buffer) { answer = $0 }
                #expect(answer == nil, "the probe answered inside the call that asked")
                serve { answer != nil }
                return answer
            }
            #expect(probe(try await linear(in: fixture, keeping: &kept)) == true)
            #expect(
                probe(try tiled(try tiledLayouts(fixture), in: fixture, keeping: &kept)) == true)
            // A layout no renderer samples.
            let unsampled = try await linear(
                named: 0x00ff_ffff_ffff_fff0, in: fixture, keeping: &kept)
            #expect(probe(unsampled) == false)
            let log = try attach(unsampled, content: 1, at: Self.onFirst, in: fixture)
            #expect(log.released.isEmpty, "the refusal came inside the call that asked")
            serve { log.released.count == 2 }
            #expect(log.released == ["refused", "retired"])
        }
    }

    /// A GPU's renderer leaves with the last display device it draws for,
    /// letting go of everything it held so the GPU can suspend: a client's
    /// buffer goes back once, when the renderer that stays lets go of it
    /// too. The other GPU's output presents throughout, and the renderer
    /// that stays answers what the desktop asks.
    @Test func gpuDRM_aGPUWhoseLastDisplayLeavesReleasesItsRenderer() async throws {
        try await withFixture { fixture in
            var kept: [AnyObject] = []
            defer { withExtendedLifetime(kept) {} }
            var left: [Int] = []
            fixture.presenter.onRendererLeft = { left.append($0) }
            let first = [fixture.outputs[0]]
            let shown = try attach(
                try await linear(in: fixture, keeping: &kept), content: 1,
                at: Self.spanning(fixture), in: fixture)
            try draw(fixture)
            #expect(try await holdings(fixture).map(\.imports) == [1, 1])

            let removed = DrmNodeEvent(action: .removed, path: fixture.secondCard, seat: "seat0")
            #expect(fixture.presenter.hear([removed]))
            try await reconcile(fixture, keeping: first)
            #expect(left == [1])
            #expect(fixture.presenter.renderers.keys.sorted() == [0])
            #expect(fixture.presenter.renderDevices.keys.sorted() == [0])

            try draw(fixture, outputs: first)
            #expect(shown.released.isEmpty)
            var importable: Bool?
            fixture.service.probeDmabuf(try await linear(in: fixture, keeping: &kept)) {
                importable = $0
            }
            serve { importable != nil }
            #expect(importable == true)
            _ = try attach(
                try await linear(in: fixture, keeping: &kept), content: 2, at: Self.onFirst,
                in: fixture)
            try draw(fixture, outputs: first)
            serve { shown.released == ["retired"] }
            #expect(shown.released == ["retired"])
            #expect(fixture.service.failure == nil)
        }
    }

    /// A display device is open only while it shows a display: turning off
    /// the last display a GPU shows closes its device and releases the GPU,
    /// as a lid closing over its panel does, though the display stays
    /// connected and proposed. Turning it on opens the device again under
    /// its own output ID, and the GPU joins once more.
    @Test func gpuDRM_aGPUWhoseDisplaysAreOffSleeps() async throws {
        try await withFixture { fixture in
            var joined: [Int] = []
            var left: [Int] = []
            fixture.presenter.onRendererJoined = { place in
                joined.append(place)
                fixture.service.rendererJoined(place)
            }
            fixture.presenter.onRendererLeft = { left.append($0) }
            let first = fixture.outputs[0]
            let second = fixture.outputs[1]
            try draw(fixture)

            try await reconcile(fixture, keeping: [first])
            #expect(fixture.presenter.displays.keys.sorted() == [0])
            #expect(left == [1])
            #expect(fixture.presenter.renderDevices.keys.sorted() == [0])
            try draw(fixture, outputs: [first])

            let proposal = try require(
                await fixture.presenter.proposeTopology(), "the displays proposed no topology")
            let off = try require(
                proposal.outputs.first { $0.id == second.id }, "the display that is off left")
            #expect(!off.driven)
            #expect(fixture.presenter.displays.keys.sorted() == [0])
            try await fixture.presenter.attach(
                off, Self.attachment(of: off, at: Double(fixture.boundary)))
            fixture.presenter.commitTopology(
                generation: proposal.generation, appliedOutputIDs: [first.id, second.id])
            await fixture.presenter.closeEmptyDisplays()
            #expect(joined == [2])
            #expect(fixture.presenter.rendererPlace(of: second.id) == 2)
            #expect(fixture.presenter.renderDevices.keys.sorted() == [0, 2])
            try draw(fixture)
            #expect(fixture.service.failure == nil)
        }
    }

    /// A GPU that goes takes its displays with it. The desktop asks its
    /// renderer nothing more, and the renderer leaves once its display
    /// device closed, without waiting for the GPU, while the other GPU's
    /// output presents.
    @Test func gpuDRM_aGPUThatGoesLeavesTheOtherPresenting() async throws {
        try await withFixture { fixture in
            var kept: [AnyObject] = []
            defer { withExtendedLifetime(kept) {} }
            var left: [Int] = []
            fixture.presenter.onRendererLeft = { left.append($0) }
            let first = [fixture.outputs[0]]
            let shown = try attach(
                try await linear(in: fixture, keeping: &kept), content: 1,
                at: Self.spanning(fixture), in: fixture)
            try draw(fixture)

            let removed = DrmNodeEvent(action: .removed, path: fixture.secondRender, seat: "seat0")
            #expect(fixture.presenter.hear([removed]))
            #expect(left == [1])
            #expect(fixture.presenter.renderDevices.keys.sorted() == [0])
            #expect(!fixture.presenter.post(to: 1) { _ in })
            try await reconcile(fixture, keeping: first)
            #expect(fixture.presenter.renderers.keys.sorted() == [0])
            #expect(left == [1])

            try draw(fixture, outputs: first)
            fixture.service.releaseClientSurface(Self.dmabufSurface)
            _ = try await holdings(fixture, at: [0])
            serve { shown.released == ["retired"] }
            #expect(shown.released == ["retired"])
            #expect(fixture.service.failure == nil)
        }
    }

    /// A display device replaced while the session is paused, with frames on
    /// their way when it paused: the old device's binding never presents
    /// again, the display that stayed resumes at once, and the new device's
    /// display presents through a renderer of its own once the old one
    /// closed.
    @Test func gpuDRM_aDisplayDeviceReplacedDuringAPauseShowsAgain() async throws {
        try await withFixture { fixture in
            var joined: [Int] = []
            fixture.presenter.onRendererJoined = { place in
                joined.append(place)
                fixture.service.rendererJoined(place)
            }
            var changes = 0
            fixture.presenter.onDevicesChanged = { changes += 1 }
            let (first, second) = (fixture.outputs[0], fixture.outputs[1])
            try draw(fixture)
            let old = try require(
                fixture.presenter.bindingGenerations[second.id], "the output has no binding")
            try pause(fixture)

            #expect(
                fixture.presenter.hear([
                    DrmNodeEvent(action: .removed, path: fixture.secondCard, seat: "seat0"),
                    DrmNodeEvent(action: .added, path: fixture.secondCard, seat: "seat0"),
                ]))
            #expect(fixture.presenter.resumeSession())
            #expect(try await attachProposed(fixture).map(\.id) == [first.id])
            #expect(fixture.presenter.displays.keys.sorted() == [0])
            #expect(changes == 1, "the desktop was not told to read the new device")
            try draw(fixture, outputs: [first])

            let outputs = try await attachProposed(fixture)
            #expect(outputs.map(\.id) == [first.id, second.id])
            #expect(joined == [2])
            #expect(fixture.presenter.rendererPlace(of: second.id) == 2)
            #expect(fixture.presenter.bindingGenerations[second.id] != old)
            try draw(fixture)
            #expect(fixture.service.failure == nil)
        }
    }

    /// The seat can give the session back before udev's report that a display
    /// device went is heard. That device answers nothing more, and the other
    /// display resumes without it.
    @Test func gpuDRM_aDeviceThatWentUnheardDoesNotKeepTheSessionPaused() async throws {
        try await withFixture { fixture in
            let first = fixture.outputs[0]
            try draw(fixture)
            try pause(fixture)
            let gone = try await goneDescriptor()
            let device = try require(fixture.presenter.displays[1]?.device, "it is not open")
            try require(dup2(gone, device.fileDescriptor) >= 0, "dup2 failed")
            close(gone)

            #expect(fixture.presenter.resumeSession())
            #expect(try await attachProposed(fixture).map(\.id) == [first.id])
            try draw(fixture, outputs: [first])
            let removed = DrmNodeEvent(action: .removed, path: fixture.secondCard, seat: "seat0")
            _ = fixture.presenter.hear([removed])
            #expect(try await attachProposed(fixture).map(\.id) == [first.id])
            #expect(fixture.presenter.displays.keys.sorted() == [0])
            try draw(fixture, outputs: [first])
            #expect(fixture.service.failure == nil)
        }
    }

    /// A GPU that arrives joins without disturbing the output that runs: a
    /// display connecting to its display device is read and proposed, and
    /// showing it opens the device and starts its renderer, which every
    /// request of the desktop reaches from then on. It holds nothing a client
    /// committed before, so the desktop replays it the surface's newest SHM
    /// image, which it uploads once its output shows the surface.
    @Test func gpuDRM_aGPUThatArrivesJoinsWithoutDisturbingTheOther() async throws {
        try await withFixture(secondArrives: true) { fixture in
            var joined: [Int] = []
            fixture.presenter.onRendererJoined = { place in
                joined.append(place)
                fixture.service.rendererJoined(place)
            }
            let running = fixture.outputs[0]
            let upload = try upload(content: 1, at: Self.onFirst, in: fixture)
            try draw(fixture)
            let generation = fixture.presenter.bindingGenerations[running.id]
            #expect(fixture.presenter.renderDevices.keys.sorted() == [0])

            let connected = DrmNodeEvent(action: .hotplug, path: fixture.secondCard, seat: "seat0")
            #expect(fixture.presenter.hear([connected]))
            let proposal = try require(
                await fixture.presenter.proposeTopology(), "the displays proposed no topology")
            // Reading it opened nothing.
            #expect(joined.isEmpty)
            #expect(fixture.presenter.displays.keys.sorted() == [0])
            let arrived = try require(
                proposal.outputs.first { DeviceConnector(outputID: $0.id).device == 1 },
                "the arriving display device has no output")
            #expect(!arrived.driven)
            try await fixture.presenter.attach(
                arrived, Self.attachment(of: arrived, at: Double(fixture.boundary)))
            #expect(joined == [1])
            #expect(fixture.presenter.renderDevices.keys.sorted() == [0, 1])
            fixture.presenter.commitTopology(
                generation: proposal.generation, appliedOutputIDs: [running.id, arrived.id])
            await fixture.presenter.closeEmptyDisplays()
            #expect(fixture.presenter.bindingGenerations[running.id] == generation)
            #expect(fixture.presenter.rendererPlace(of: arrived.id) == 1)

            fixture.service.replayShm(Self.shmSurface, upload: upload, content: 1, on: 1)
            try show(Self.shmSurface, at: Self.onNarrowed(fixture), in: fixture)
            try draw(fixture, outputs: [running, arrived])
            #expect(try await holdings(fixture, at: [1]).map(\.uploads) == [1])
            #expect(fixture.service.failure == nil)
        }
    }
}
