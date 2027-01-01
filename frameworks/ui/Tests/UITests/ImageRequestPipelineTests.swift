import Foundation
import BitmeadowGraphics
import Layers
import UITestSupport
internal import BitmeadowSynchronization
import Testing

@testable import BitmeadowUI

@MainActor
@Suite(.uiContext, .serialized)
struct ImageRequestPipelineTests {
    @MainActor
    private final class RecordingLifecycle: ImageLifecycle, @unchecked Sendable {
        private nonisolated let releases = Lock<[UInt64]>([])

        nonisolated func retain(resourceHostHandle: UInt64, handle: UInt64) {}

        nonisolated func release(resourceHostHandle: UInt64, handle: UInt64) {
            releases.withLock { $0.append(handle) }
        }

        nonisolated var releaseCount: Int { releases.withLock { $0.count } }
    }

    private final class Registrar: ImageRegistrar {
        struct Registration: Equatable {
            var path: String
            var width: UInt32
            var height: UInt32
        }

        var registrations: [Registration] = []
        var nextHandle: UInt64 = 1
        let lifecycle = RecordingLifecycle()
        lazy var runtimeHost: LayerRuntimeHost = {
            let inMemory = LayerRuntimeHost.inMemory()
            return LayerRuntimeHost(
                operations: Host(
                    imageRegistrar: self,
                    paintContentRegistrar: inMemory.operations.paintContentRegistrar,
                    runtimeEffectRegistrar: inMemory.operations.runtimeEffectRegistrar,
                    clientSurfaceBinder: inMemory.operations.clientSurfaceBinder,
                    contextIDAllocator: inMemory.operations.contextIDAllocator,
                    implicitActionRegistrar: inMemory.operations.implicitActionRegistrar),
                lifecycle: LifecycleHost(
                    imageLifecycle: lifecycle,
                    paintContentLifecycle: inMemory.lifecycle.paintContentLifecycle,
                    runtimeEffectLifecycle: inMemory.lifecycle.runtimeEffectLifecycle,
                    snapshotLifecycle: inMemory.lifecycle.snapshotLifecycle,
                    clientSurfaceLifecycle: inMemory.lifecycle.clientSurfaceLifecycle,
                    contextIDAllocator: inMemory.lifecycle.contextIDAllocator))
        }()

        func register(
            path: String,
            maxWidth: UInt32,
            maxHeight: UInt32
        ) throws(ImageRegistrationError) -> UInt64 {
            registrations.append(
                Registration(
                    path: path,
                    width: maxWidth,
                    height: maxHeight))
            defer { nextHandle &+= 1 }
            return nextHandle
        }

        func register(
            encoded: [UInt8],
            maxWidth: UInt32,
            maxHeight: UInt32
        ) throws(ImageRegistrationError) -> UInt64 {
            defer { nextHandle &+= 1 }
            return nextHandle
        }

        func register(
            pixels: [UInt8],
            width: UInt32,
            height: UInt32,
            rowStride: UInt32,
            order: PixelChannelOrder,
            isPremultiplied: Bool
        ) throws(ImageRegistrationError) -> UInt64 {
            defer { nextHandle &+= 1 }
            return nextHandle
        }
    }

    private final class FetchCount: Sendable {
        private let count = Lock(0)
        func increment() { count.withLock { $0 += 1 } }
        var value: Int { count.withLock { $0 } }
    }

    private final class HeaderLog: Sendable {
        private let log = Lock<[[RemoteImageRequest.Header]]>([])
        func append(_ headers: [RemoteImageRequest.Header]) { log.withLock { $0.append(headers) } }
        var value: [[RemoteImageRequest.Header]] { log.withLock { $0 } }
    }

    private actor ResolverGate {
        private(set) var calls: [ImageSourceQuery] = []
        private var continuations: [CheckedContinuation<String?, Never>] = []

        func resolve(_ query: ImageSourceQuery) async -> String? {
            calls.append(query)
            return await withCheckedContinuation {
                continuations.append($0)
            }
        }

        func resumeNext(_ source: String?) {
            guard !continuations.isEmpty else { return }
            continuations.removeFirst().resume(returning: source)
        }

        var callCount: Int { calls.count }
    }

    private actor MissingResolver {
        private(set) var callCount = 0

        func resolve(_ query: ImageSourceQuery) -> String? {
            _ = query
            callCount += 1
            return nil
        }
    }

    private func installRegistrar() -> Registrar {
        let registrar = Registrar()
        return registrar
    }

    private func request(
        id: UInt64,
        source: ImageRequestSource = .resource(ImageFixtures.png("image.png")),
        size: Size = Size(width: 16, height: 16),
        scale: BackingScaleFactor = .one,
        appearance: Appearance = .dark,
        themeGeneration: UInt64 = 0,
        cancellationGeneration: UInt64 = 1
    ) -> ImageRequest {
        ImageRequest(
            id: ImageRequestID(rawValue: id),
            source: source,
            targetSize: size,
            backingScaleFactor: scale,
            appearance: appearance,
            iconThemeGeneration: themeGeneration,
            cancellationGeneration: cancellationGeneration)
    }

    private func hostedContext(
        resolver: ImageSourceResolver = .directResourcesOnly,
        runtimeHost: LayerRuntimeHost = .inMemory()
    ) -> UIContext {
        UIContext(
            services: UIHostServices(
                textSystem: TextSystem(),
                pasteboard: Pasteboard(
                    adapter: InMemoryPasteboardAdapter()),
                imageSourceResolver: resolver,
                requiresTextBackend: false,
                diagnosticSink: { _ in }),
            resourceHostHandle: 7,
            runtimeHost: runtimeHost)
    }

    private func wait(
        until predicate: @escaping @MainActor () async -> Bool
    ) async {
        while !(await predicate()) {
            await Task.yield()
        }
    }

    @Test func duplicateRequestsCoalesceResolutionAndRegistration() async {
        let registrar = installRegistrar()
        let gate = ResolverGate()
        let pipeline = ImageRequestPipeline(
            resourceHostHandle: 7,
            runtimeHost: registrar.runtimeHost,
            resolver: ImageSourceResolver {
                await gate.resolve($0)
            })
        let source = ImageRequestSource.icon(
            name: "browser",
            theme: "Adwaita")
        var handles: [UInt64] = []
        let first = pipeline.request(request(id: 1, source: source)) {
            if case .success(let resource) = $0.outcome {
                handles.append(resource.handle.id)
            }
        }
        let second = pipeline.request(request(id: 2, source: source)) {
            if case .success(let resource) = $0.outcome {
                handles.append(resource.handle.id)
            }
        }
        _ = [first, second]

        await wait { await gate.callCount == 1 }
        #expect(pipeline.inFlightRequestCount == 1)
        #expect(pipeline.consumerCount == 2)
        await gate.resumeNext("/icons/browser.svg")
        await wait { handles.count == 2 }

        #expect(handles[0] == handles[1])
        #expect(
            registrar.registrations == [
                .init(path: "/icons/browser.svg", width: 16, height: 16)
            ])
        #expect(pipeline.inFlightRequestCount == 0)
        #expect(pipeline.cachedEntryCount == 1)
    }

    @Test func cancellingOneCoalescedConsumerLeavesTheOtherAlive() async {
        let registrar = installRegistrar()
        let gate = ResolverGate()
        let pipeline = ImageRequestPipeline(
            resourceHostHandle: 7,
            runtimeHost: registrar.runtimeHost,
            resolver: ImageSourceResolver {
                await gate.resolve($0)
            })
        let source = ImageRequestSource.icon(
            name: "terminal",
            theme: "Adwaita")
        var completed: [UInt64] = []
        let first = pipeline.request(request(id: 1, source: source)) {
            completed.append($0.requestID.rawValue)
        }
        let second = pipeline.request(request(id: 2, source: source)) {
            completed.append($0.requestID.rawValue)
        }
        first.cancel()
        _ = second

        await wait { await gate.callCount == 1 }
        await gate.resumeNext("/icons/terminal.svg")
        await wait { !completed.isEmpty }
        #expect(completed == [2])
        #expect(pipeline.consumerCount == 0)
    }

    @Test func cacheKeysSeparateScaleAppearanceAndThemeGeneration() async {
        let registrar = installRegistrar()
        let pipeline = ImageRequestPipeline(
            resourceHostHandle: 7,
            runtimeHost: registrar.runtimeHost,
            resolver: ImageSourceResolver { _ in "/icon.svg" })
        let icon = ImageRequestSource.icon(
            name: "app",
            theme: "test")
        var completions = 0
        var tokens: [ImageRequestToken] = []
        for value in [
            request(id: 1, source: icon),
            request(
                id: 2,
                source: icon,
                scale: BackingScaleFactor(Double(2))),
            request(id: 3, source: icon, appearance: .light),
            request(id: 4, source: icon, themeGeneration: 1),
        ] {
            let expected = completions + 1
            tokens.append(
                pipeline.request(value) { _ in
                    completions += 1
                })
            await wait { completions == expected }
        }
        #expect(
            registrar.registrations.map {
                ($0.width, $0.height)
            }.elementsEqual(
                [
                    (16, 16),
                    (32, 32),
                    (16, 16),
                    (16, 16),
                ], by: ==))
        #expect(pipeline.cachedEntryCount == 4)
    }

    @Test func positiveAndNegativeCachesRemainBounded() async {
        let registrar = installRegistrar()
        let pipeline = ImageRequestPipeline(
            resourceHostHandle: 7,
            runtimeHost: registrar.runtimeHost,
            limits: ImageRequestCacheLimits(
                maximumEntries: 2,
                maximumDecodedBytes: 2 * 16 * 16 * 4,
                maximumNegativeEntries: 2,
                maximumInFlightRequests: 2,
                negativeResultLifetime: .seconds(5)))
        var completions = 0
        var tokens: [ImageRequestToken] = []
        for index in 0..<10 {
            let expected = completions + 1
            tokens.append(
                pipeline.request(
                    request(
                        id: UInt64(index + 1),
                        source: .resource(ImageFixtures.png("\(index).png"))
                    )
                ) { _ in completions += 1 })
            await wait { completions == expected }
        }
        #expect(registrar.registrations.count == 10)
        #expect(pipeline.cachedEntryCount == 2)
        #expect(pipeline.cachedDecodedByteCost <= 2 * 16 * 16 * 4)

        let missPipeline = ImageRequestPipeline(
            resourceHostHandle: 7,
            runtimeHost: .inMemory(),
            resolver: ImageSourceResolver { _ in nil },
            limits: ImageRequestCacheLimits(
                maximumEntries: 2,
                maximumDecodedBytes: 2_048,
                maximumNegativeEntries: 2,
                maximumInFlightRequests: 2,
                negativeResultLifetime: .seconds(5)))
        var misses = 0
        for index in 0..<10 {
            tokens.append(
                missPipeline.request(
                    request(
                        id: UInt64(index + 100),
                        source: .icon(name: "\(index)", theme: "test")
                    )
                ) { _ in misses += 1 })
            await wait { misses == index + 1 }
        }
        #expect(missPipeline.negativeEntryCount == 2)
    }

    @Test func negativeResultsSuppressRepeatedWorkThenRetry() async {
        let missing = MissingResolver()
        let pipeline = ImageRequestPipeline(
            resourceHostHandle: 7,
            runtimeHost: .inMemory(),
            clock: testUIContext().clock,
            resolver: ImageSourceResolver {
                await missing.resolve($0)
            },
            limits: ImageRequestCacheLimits(
                maximumEntries: 2,
                maximumDecodedBytes: 2_048,
                maximumNegativeEntries: 2,
                maximumInFlightRequests: 2,
                negativeResultLifetime: .milliseconds(5)))
        let source = ImageRequestSource.icon(
            name: "missing",
            theme: "test")
        var completed = 0
        var tokens: [ImageRequestToken] = []
        tokens.append(
            pipeline.request(
                request(
                    id: 1,
                    source: source
                )
            ) { _ in completed += 1 })
        await wait { completed == 1 }
        tokens.append(
            pipeline.request(
                request(
                    id: 2,
                    source: source
                )
            ) { _ in completed += 1 })
        #expect(completed == 2)
        #expect(await missing.callCount == 1)

        testUIClock().advance(by: .nanoseconds(4_999_999))
        tokens.append(
            pipeline.request(
                request(
                    id: 3,
                    source: source
                )
            ) { _ in completed += 1 })
        await wait { completed == 3 }
        #expect(await missing.callCount == 1)

        testUIClock().advance(by: .nanoseconds(1))
        tokens.append(
            pipeline.request(
                request(
                    id: 4,
                    source: source
                )
            ) { _ in completed += 1 })
        await wait { completed == 4 }
        #expect(await missing.callCount == 2)
        _ = tokens
    }

    @Test func directResourcesIgnoreAppearanceAndIconThemeChanges() async {
        let registrar = installRegistrar()
        let pipeline = ImageRequestPipeline(
            resourceHostHandle: 7,
            runtimeHost: registrar.runtimeHost)
        var completed = 0
        var tokens: [ImageRequestToken] = []
        for value in [
            request(id: 1),
            request(id: 2, appearance: .light),
            request(id: 3, themeGeneration: 42),
        ] {
            let expected = completed + 1
            tokens.append(pipeline.request(value) { _ in completed += 1 })
            await wait { completed == expected }
        }
        #expect(registrar.registrations.count == 1)
        #expect(pipeline.cachedEntryCount == 1)
        _ = tokens
    }

    @Test func sourceReplacementAndDetachRejectLateMutation() async {
        let registrar = installRegistrar()
        let gate = ResolverGate()
        let services = UIHostServices(
            textSystem: TextSystem(),
            pasteboard: Pasteboard(adapter: InMemoryPasteboardAdapter()),
            imageSourceResolver: ImageSourceResolver {
                await gate.resolve($0)
            },
            requiresTextBackend: false,
            diagnosticSink: { _ in })
        let context = UIContext(
            services: services,
            resourceHostHandle: 7,
            runtimeHost: registrar.runtimeHost)
        let view = context.construct {
            let view = ImageView()
            view.frame = Rect(x: 0, y: 0, width: 16, height: 16)
            view.source = .icon(name: "old", theme: "test")
            view.layoutIfNeeded()
            return view
        }
        await wait { await gate.callCount == 1 }
        view.source = .icon(name: "new", theme: "test")
        await wait { await gate.callCount == 2 }
        await gate.resumeNext("/old.png")
        await gate.resumeNext("/new.png")
        await wait { view.loadState == .loaded }
        #expect(view.resource?.path == "/new.png")
        #expect(registrar.registrations.map(\.path) == ["/new.png"])

        view.source = .icon(name: "pending", theme: "test")
        await wait { await gate.callCount == 3 }
        let window = context.construct {
            let window = Window(
                frame: Rect(x: 0, y: 0, width: 16, height: 16))
            window.setContentView(view)
            return window
        }
        _ = window
        view.removeFromSuperview()
        #expect(view.resource == nil)
        #expect(context.imageRequests.consumerCount == 0)
        await gate.resumeNext("/pending.png")
        await Task.yield()
        #expect(view.resource == nil)
    }

    @Test func imageViewOwnsPlaceholderFailureAndScalePolicy() async {
        let registrar = installRegistrar()
        let context = hostedContext(
            resolver: ImageSourceResolver { _ in nil })
        let failed = context.construct {
            let view = ImageView()
            view.placeholderImage = ImageHandle(id: 90)
            view.failureImage = ImageHandle(id: 91)
            view.frame = Rect(x: 0, y: 0, width: 12, height: 10)
            view.source = .icon(name: "missing", theme: "test")
            view.layoutIfNeeded()
            return view
        }
        #expect(failed.loadState == .loading)
        #expect(failed.image == ImageHandle(id: 90))
        await wait {
            if case .failed = failed.loadState { return true }
            return false
        }
        #expect(failed.image == ImageHandle(id: 91))

        let directContext = hostedContext(runtimeHost: registrar.runtimeHost)
        let direct = directContext.construct {
            let view = ImageView()
            view.frame = Rect(x: 0, y: 0, width: 12, height: 10)
            view.source = .resource(ImageFixtures.png("scale.png"))
            view.layoutIfNeeded()
            return view
        }
        await wait { direct.loadState == .loaded }
        #expect(
            registrar.registrations.last
                == .init(
                    path: ImageFixtures.png("scale.png"),
                    width: 12,
                    height: 10))
        direct.requestBackingScaleFactor =
            BackingScaleFactor(Double(2))
        await wait {
            direct.loadState == .loaded
                && direct.resource?.decodeSize
                    == Size(width: 24, height: 20)
        }
        #expect(
            registrar.registrations.last
                == .init(
                    path: ImageFixtures.png("scale.png"),
                    width: 24,
                    height: 20))
    }

    @Test func pressureDuringResolutionPreservesReadersWithoutRefillingCache() async {
        let registrar = installRegistrar()
        let gate = ResolverGate()
        let pipeline = ImageRequestPipeline(
            resourceHostHandle: 7, runtimeHost: registrar.runtimeHost,
            resolver: ImageSourceResolver { await gate.resolve($0) })
        let source = ImageRequestSource.icon(name: "terminal", theme: "Adwaita")
        var held: ImageResource?
        let token = pipeline.request(request(id: 1, source: source)) {
            if case .success(let resource) = $0.outcome { held = resource }
        }
        defer { token.cancel() }
        await wait { await gate.callCount == 1 }
        pipeline.handleMemoryPressure()
        await gate.resumeNext("/icons/terminal.svg")
        await wait { held != nil }
        #expect(pipeline.cachedEntryCount == 0)
        #expect(registrar.lifecycle.releaseCount == 0)
        held = nil
        await wait { registrar.lifecycle.releaseCount == 1 }
        var completed = false
        let next = pipeline.request(request(id: 2)) { _ in completed = true }
        defer { next.cancel() }
        await wait { completed }
        #expect(pipeline.cachedEntryCount == 1)
        pipeline.setCacheBudget(bytes: 1)
        #expect(pipeline.cachedDecodedByteCost == 0)
        #expect(pipeline.cachedEntryCount == 0)
    }

    @Test func memoryPressureAndShutdownHaveExplicitTerminalState() async {
        let registrar = installRegistrar()
        let pipeline = ImageRequestPipeline(
            resourceHostHandle: 7,
            runtimeHost: registrar.runtimeHost)
        var completed = 0
        let token = pipeline.request(request(id: 1)) { _ in completed += 1 }
        _ = token
        await wait { completed == 1 }
        #expect(pipeline.cachedEntryCount == 1)
        pipeline.handleMemoryPressure()
        #expect(pipeline.cachedEntryCount == 0)
        #expect(registrar.lifecycle.releaseCount == 1)

        pipeline.shutdown()
        var failure: ImageRequestFailure?
        _ = pipeline.request(request(id: 2)) {
            if case .failure(let value) = $0.outcome {
                failure = value
            }
        }
        #expect(failure == .shutdown)
    }

    /// A file or `data:` source resolves to the size its header states, in
    /// each format the renderer decodes, without the pixels being decoded.
    @Test func sourcesResolveToTheSizeTheirHeaderStates() async throws {
        let pipeline = ImageRequestPipeline(resourceHostHandle: 7, runtimeHost: .inMemory())
        func size(_ source: ImageRequestSource) async -> Size? {
            guard case .success(let resolved) = await pipeline.resolve(source) else { return nil }
            return resolved.pixelSize
        }
        func dataURI(_ bytes: [UInt8]) -> ImageRequestSource {
            .resource("data:image/x;base64," + Data(bytes).base64EncodedString())
        }

        #expect(
            await size(.resource(ImageFixtures.png("wide.png", width: 30, height: 20)))
                == Size(width: 30, height: 20))
        #expect(
            await size(dataURI(ImageFixtures.pngHeader(width: 7, height: 9)))
                == Size(width: 7, height: 9))
        // A JPEG whose frame header follows an application segment.
        let jpeg: [UInt8] =
            [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x06, 0x4A, 0x46, 0x49, 0x46]
            + [0xFF, 0xC0, 0x00, 0x11, 0x08, 0x00, 0x48, 0x00, 0x64, 0x03]
        #expect(await size(dataURI(jpeg)) == Size(width: 100, height: 72))
        let gif = Array("GIF89a".utf8) + [0x0A, 0x00, 0x05, 0x00] + [0, 0, 0, 0, 0, 0]
        #expect(await size(dataURI(gif)) == Size(width: 10, height: 5))
        var webp = Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WEBPVP8X".utf8)
        webp += [10, 0, 0, 0, 0, 0, 0, 0] + [0x3F, 0x01, 0x00] + [0xC7, 0x00, 0x00]
        #expect(await size(dataURI(webp)) == Size(width: 320, height: 200))
        let svg = Array(#"<?xml version="1.0"?><svg width="10" height="10"/>"#.utf8)
        guard case .success(let vector) = await pipeline.resolve(dataURI(svg)) else {
            Issue.record("an SVG document resolves")
            return
        }
        #expect(vector.pixelSize == nil)
    }

    @Test func fileHeaderSpansMultipleReads() async throws {
        let pipeline = ImageRequestPipeline(resourceHostHandle: 7, runtimeHost: .inMemory())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("山-\(UUID()).jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        // An APP1 segment with 8192 payload bytes pushes the frame marker
        // past the initial 4096-byte read. The last read ends before capacity.
        var bytes: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE1, 0x20, 0x02]
        bytes += [UInt8](repeating: 0, count: 8192)
        bytes += [0xFF, 0xC0, 0x00, 0x11, 0x08, 0x00, 0x48, 0x00, 0x64, 0x03]
        try Data(bytes).write(to: file)
        let result = await pipeline.resolve(.resource(file.path))
        #expect(try result.get().pixelSize == Size(width: 100, height: 72))
        let invalid = await pipeline.resolve(.resource(file.path + "\0suffix"))
        guard case .failure(.unresolved) = invalid else {
            Issue.record("A path with an embedded NUL must not open its prefix")
            return
        }
    }

    /// A source that cannot be read or fetched fails as unresolved; bytes
    /// that are not an image fail as undecodable.
    @Test func unreadableSourcesFailWithTheirReason() async {
        let pipeline = ImageRequestPipeline(resourceHostHandle: 7, runtimeHost: .inMemory())
        func failure(_ source: ImageRequestSource) async -> ImageRequestFailure? {
            guard case .failure(let failure) = await pipeline.resolve(source) else { return nil }
            return failure
        }
        #expect(await failure(.resource("/nonexistent/missing.png")) == .unresolved)
        #expect(
            await failure(.resource("data:text/plain;base64,bm90IGFuIGltYWdlIGF0IGFsbA=="))
                == .undecodable)
        let remote = ImageRequestSource.remote(
            RemoteImageRequest(url: "http://example.invalid/a.png"))
        #expect(await failure(remote) == .unresolved)
        pipeline.remoteImageLoader = RemoteImageLoader { _ in throw CancellationError() }
        #expect(await failure(remote) == .unresolved)
    }

    @Test func shutdownRetiresBothWaitersForALateImage() async {
        let pipeline = ImageRequestPipeline(resourceHostHandle: 7, runtimeHost: .inMemory())
        let (started, signal) = AsyncStream<CheckedContinuation<[UInt8], Never>>.makeStream()
        pipeline.remoteImageLoader = RemoteImageLoader { _ in
            // The transport can outlive cancellation of the requesting task.
            await withCheckedContinuation { continuation in
                if case .terminated = signal.yield(continuation) {
                    continuation.resume(returning: [])
                    Issue.record("expected a single shared fetch")
                }
            }
        }
        let source = ImageRequestSource.remote(RemoteImageRequest(url: "https://images.test/late"))
        let first = Task.immediate { await pipeline.resolve(source) }
        var events = started.makeAsyncIterator()
        let reply = await events.next()!
        signal.finish()
        let second = Task.immediate { await pipeline.resolve(source) }
        pipeline.shutdown()
        reply.resume(returning: ImageFixtures.pngHeader(width: 10, height: 10))
        for waiter in [first, second] {
            guard case .failure(.shutdown) = await waiter.value else {
                Issue.record("a retired image escaped shutdown")
                continue
            }
        }
        #expect(pipeline.cachedResolution(for: source) == nil)
    }

    /// A remote image is fetched once through the loader: requests at two
    /// sizes, and a measurement, share the cached resolution.
    @Test func remoteSourcesFetchOnceAndShareTheResolution() async {
        let registrar = installRegistrar()
        let fetches = FetchCount()
        let pipeline = ImageRequestPipeline(
            resourceHostHandle: 7, runtimeHost: registrar.runtimeHost)
        pipeline.remoteImageLoader = RemoteImageLoader { request in
            #expect(request.url == "http://images.test/photo.png")
            fetches.increment()
            return ImageFixtures.pngHeader(width: 640, height: 480)
        }
        let source = ImageRequestSource.remote(
            RemoteImageRequest(url: "http://images.test/photo.png"))
        var resources: [ImageResource] = []
        var tokens: [ImageRequestToken] = []
        for (id, size) in [(1, 16.0), (2, 32.0)] {
            tokens.append(
                pipeline.request(
                    request(id: UInt64(id), source: source, size: Size(width: size, height: size))
                ) {
                    if case .success(let resource) = $0.outcome { resources.append(resource) }
                })
        }
        await wait { resources.count == 2 }
        #expect(fetches.value == 1)
        #expect(resources.allSatisfy { $0.pixelSize == Size(width: 640, height: 480) })
        #expect(pipeline.cachedResolution(for: source)?.pixelSize == Size(width: 640, height: 480))
        guard case .success = await pipeline.resolve(source) else {
            Issue.record("a cached remote source resolves")
            return
        }
        #expect(fetches.value == 1)
        let before = pipeline.cachedDecodedByteCost
        let reload = ImageRequestSource.remote(
            RemoteImageRequest(url: "http://images.test/photo.png", cachePolicy: .reload))
        let replacement = pipeline.request(
            request(id: 3, source: reload, size: Size(width: 16, height: 16))
        ) {
            if case .success(let resource) = $0.outcome { resources.append(resource) }
        }
        defer { replacement.cancel() }
        await wait { resources.count == 3 }
        #expect(fetches.value == 2)
        #expect(pipeline.cachedEntryCount == 2)
        #expect(pipeline.cachedDecodedByteCost == before)
        _ = tokens
    }

    /// Headers are part of which image a request names and reach the loader;
    /// a reload fetches again and replaces the cached image, and a cache-only
    /// request answers from the cache without fetching, or fails.
    @Test func remoteHeadersAndCachePoliciesShapeEachFetch() async {
        let pipeline = ImageRequestPipeline(resourceHostHandle: 7, runtimeHost: .inMemory())
        let fetches = FetchCount()
        let sentHeaders = HeaderLog()
        pipeline.remoteImageLoader = RemoteImageLoader { request in
            fetches.increment()
            sentHeaders.append(request.headers)
            // The second fetch of any image answers with a larger one.
            return ImageFixtures.pngHeader(width: 10 * fetches.value, height: 10)
        }
        let url = "http://images.test/avatar.png"
        let token = RemoteImageRequest.Header(name: "Authorization", value: "Bearer a")
        func source(_ headers: [RemoteImageRequest.Header], _ policy: ImageCachePolicy)
            -> ImageRequestSource
        {
            .remote(RemoteImageRequest(url: url, headers: headers, cachePolicy: policy))
        }
        func width(_ source: ImageRequestSource) async -> Double? {
            guard case .success(let resolved) = await pipeline.resolve(source) else { return nil }
            return resolved.pixelSize?.width
        }

        #expect(await width(source([], .cacheOnly)) == nil)
        #expect(fetches.value == 0)
        #expect(await width(source([], .useCache)) == 10)
        #expect(await width(source([token], .useCache)) == 20)
        #expect(sentHeaders.value == [[], [token]])
        #expect(await width(source([], .cacheOnly)) == 10)
        #expect(await width(source([], .reload)) == 30)
        #expect(await width(source([], .useCache)) == 30)
        #expect(fetches.value == 3)
        #expect(pipeline.cachedResolution(for: source([], .cacheOnly))?.pixelSize?.width == 30)
    }

    @Test func continuousImageListScrollingStaysWithinEveryUIBound() async {
        let registrar = installRegistrar()
        let context = hostedContext(runtimeHost: registrar.runtimeHost)
        let list = context.construct {
            let list = ListView()
            list.frame = Rect(x: 0, y: 0, width: 120, height: 96)
            list.rowHeight = 24
            list.makeRow = { ImageView() }
            list.configureRow = { view, _, index in
                guard let image = view as? ImageView else { return }
                image.source = .resource("/icons/\(index).png")
            }
            list.applySnapshot(
                try! CollectionSnapshot(ids: Array(0..<10_000)))
            list.layoutIfNeeded()
            return list
        }

        for step in 0..<500 {
            list.contentOffset.y = Double(step * 48)
            await Task.yield()
        }
        await wait {
            context.imageRequests.inFlightRequestCount == 0
        }

        // The viewport's rows and those of the two viewports behind it.
        #expect(list.materializedRowCount <= 13)
        #expect(list.reusePoolCount <= 16)
        #expect(context.imageRequests.cachedEntryCount <= 128)
        #expect(
            context.imageRequests.cachedDecodedByteCost
                <= 64 * 1_024 * 1_024)
        #expect(registrar.registrations.count < 10_000)
        context.imageRequests.handleMemoryPressure()
        #expect(context.imageRequests.cachedEntryCount == 0)
    }
}
