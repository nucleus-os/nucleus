#if os(Android)
import Android
#elseif os(Linux)
import Glibc
#elseif canImport(Darwin) || os(Windows)
internal import Foundation
#endif
package import Layers
public import BitmeadowGeometry

/// Stable identity for one retained image consumer.
public struct ImageRequestID: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        precondition(rawValue != 0, "image request identity zero is reserved")
        self.rawValue = rawValue
    }
}

/// Semantic source identity before host-specific icon resolution.
public enum ImageRequestSource: Hashable, Sendable {
    /// A file path or encoded `data:` URI.
    case resource(String)
    /// An `http` or `https` image, fetched through the pipeline's
    /// `remoteImageLoader`.
    case remote(RemoteImageRequest)
    /// An XDG/platform icon name in a named theme.
    case icon(name: String, theme: String)

    /// The source as the pipeline's caches key it: a remote request's cache
    /// policy says how to consult the cache, not which image it names.
    var cacheIdentity: ImageRequestSource {
        guard case .remote(var request) = self else { return self }
        request.cachePolicy = .useCache
        return .remote(request)
    }

    var cachePolicy: ImageCachePolicy {
        guard case .remote(let request) = self else { return .useCache }
        return request.cachePolicy
    }
}

/// A remote image: the URL, the headers its request sends, and how the
/// pipeline's cache answers it.
public struct RemoteImageRequest: Hashable, Sendable {
    /// One request header.
    public struct Header: Hashable, Sendable {
        public var name: String
        public var value: String

        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    /// An `http` or `https` URL.
    public var url: String
    /// Sent with the request, in order. Two requests for one URL with
    /// different headers are different images: a header such as
    /// `Authorization` can change the response.
    public var headers: [Header]
    public var cachePolicy: ImageCachePolicy

    public init(url: String, headers: [Header] = [], cachePolicy: ImageCachePolicy = .useCache) {
        self.url = url
        self.headers = headers
        self.cachePolicy = cachePolicy
    }
}

/// How the pipeline's cache answers a remote image request. The cache holds
/// fetched images in memory, without expiry.
public enum ImageCachePolicy: Hashable, Sendable {
    /// A cached image when there is one; otherwise fetch it.
    case useCache
    /// Fetch the image again, and replace what the cache holds.
    case reload
    /// A cached image, or fail as unresolved without fetching.
    case cacheOnly
}

/// Fetches a remote image's encoded bytes for the request pipeline.
///
/// The pipeline caches what a loader returns; the loader owns the transport,
/// so an application that already has an HTTP client, as a React Native
/// runtime does, fetches images through it with its cookies and policy.
public struct RemoteImageLoader: Sendable {
    public typealias Fetch = @Sendable (RemoteImageRequest) async throws -> [UInt8]

    private let fetchBody: Fetch

    /// A loader that answers each request with its response body, sending
    /// the request's headers, and throws when the image cannot be fetched.
    /// The pipeline applies the request's cache policy before calling it.
    public init(fetch: @escaping Fetch) {
        fetchBody = fetch
    }

    /// The body `request` answers with. A cancelled caller discards late bytes
    /// even when the underlying transport cannot abort the transfer.
    public func fetch(_ request: RemoteImageRequest) async throws -> [UInt8] {
        try Task.checkCancellation()
        let bytes = try await fetchBody(request)
        try Task.checkCancellation()
        return bytes
    }
}

/// An image source the pipeline has read: where its encoded bytes are, and
/// the size its header states.
public struct ResolvedImageSource: Sendable {
    public enum Content: Sendable {
        /// A file the renderer reads.
        case path(String)
        /// Encoded bytes already in memory.
        case encoded([UInt8])
    }

    public let content: Content
    /// The image's size in pixels, as its header states it. `nil` for a
    /// vector document, which takes the size it is drawn at, and for an icon,
    /// whose resolver chooses a file per size.
    public let pixelSize: Size?

    public init(content: Content, pixelSize: Size?) {
        self.content = content
        self.pixelSize = pixelSize
    }

    /// The bytes the pipeline holds for this source while it is cached.
    var byteCost: Int {
        switch content {
        case .path(let path): path.utf8.count
        case .encoded(let bytes): bytes.count
        }
    }
}

/// Immutable value passed to a host resolver off the main actor.
public struct ImageSourceQuery: Sendable, Equatable {
    public let source: ImageRequestSource
    public let targetPixelWidth: UInt32
    public let targetPixelHeight: UInt32
    public let appearance: Appearance
    public let iconThemeGeneration: UInt64

    public init(
        source: ImageRequestSource,
        targetPixelWidth: UInt32,
        targetPixelHeight: UInt32,
        appearance: Appearance,
        iconThemeGeneration: UInt64
    ) {
        self.source = source
        self.targetPixelWidth = targetPixelWidth
        self.targetPixelHeight = targetPixelHeight
        self.appearance = appearance
        self.iconThemeGeneration = iconThemeGeneration
    }
}

/// Host source resolution. The renderer remains the sole decoder.
public struct ImageSourceResolver: Sendable {
    public typealias Resolve =
        @Sendable (ImageSourceQuery) async -> String?

    private let resolveBody: Resolve

    public init(resolve: @escaping Resolve) {
        resolveBody = resolve
    }

    public func resolve(_ query: ImageSourceQuery) async -> String? {
        switch query.source {
        case .resource(let source):
            return source.isEmpty ? nil : source
        case .remote:
            return nil
        case .icon:
            return await resolveBody(query)
        }
    }

    public static let directResourcesOnly = ImageSourceResolver { _ in nil }
}

/// One immutable retained-consumer request.
public struct ImageRequest: Sendable, Equatable {
    public let id: ImageRequestID
    public let source: ImageRequestSource
    /// Point-space decode target before backing-scale conversion.
    public let targetSize: Size
    public let backingScaleFactor: BackingScaleFactor
    public let appearance: Appearance
    public let iconThemeGeneration: UInt64
    public let cancellationGeneration: UInt64

    public init(
        id: ImageRequestID,
        source: ImageRequestSource,
        targetSize: Size,
        backingScaleFactor: BackingScaleFactor = .one,
        appearance: Appearance,
        iconThemeGeneration: UInt64 = 0,
        cancellationGeneration: UInt64
    ) {
        self.id = id
        self.source = source
        self.targetSize = Size(
            width: targetSize.width.isFinite
                ? max(0, targetSize.width)
                : 0,
            height: targetSize.height.isFinite
                ? max(0, targetSize.height)
                : 0)
        self.backingScaleFactor = backingScaleFactor
        self.appearance = appearance
        self.iconThemeGeneration = iconThemeGeneration
        self.cancellationGeneration = cancellationGeneration
    }
}

public enum ImageRequestFailure: Error, Sendable, Equatable {
    case invalidRequest
    /// The source names nothing that could be read or fetched.
    case unresolved
    /// The source's bytes are not an image the renderer decodes.
    case undecodable
    case registrationFailed
    case capacityExceeded
    case cancelled
    case shutdown
}

@MainActor
public enum ImageRequestOutcome {
    case success(ImageResource)
    case failure(ImageRequestFailure)
}

@MainActor
public struct ImageRequestResult {
    public let requestID: ImageRequestID
    public let cancellationGeneration: UInt64
    public let outcome: ImageRequestOutcome
}

public struct ImageRequestCacheLimits: Sendable, Equatable {
    public var maximumEntries: Int
    public var maximumDecodedBytes: Int
    public var maximumNegativeEntries: Int
    public var maximumInFlightRequests: Int
    public var negativeResultLifetime: Duration
    /// The most encoded bytes held for resolved sources, so a source drawn at
    /// a new size, or measured, is not read or fetched again.
    public var maximumResolvedBytes: Int

    public init(
        maximumEntries: Int = 128,
        maximumDecodedBytes: Int = 64 * 1_024 * 1_024,
        maximumNegativeEntries: Int = 256,
        maximumInFlightRequests: Int = 64,
        negativeResultLifetime: Duration = .seconds(5),
        maximumResolvedBytes: Int = 32 * 1_024 * 1_024
    ) {
        precondition(
            maximumEntries > 0
                && maximumDecodedBytes > 0
                && maximumNegativeEntries > 0
                && maximumInFlightRequests > 0
                && maximumResolvedBytes > 0)
        self.maximumEntries = maximumEntries
        self.maximumDecodedBytes = maximumDecodedBytes
        self.maximumNegativeEntries = maximumNegativeEntries
        self.maximumInFlightRequests = maximumInFlightRequests
        self.negativeResultLifetime = negativeResultLifetime
        self.maximumResolvedBytes = maximumResolvedBytes
    }
}

/// Cancels one consumer without cancelling coalesced consumers of the same
/// source.
@MainActor
public final class ImageRequestToken {
    private weak var pipeline: ImageRequestPipeline?
    private let subscriptionID: UInt64
    private var isCancelled = false

    package init(
        pipeline: ImageRequestPipeline?,
        subscriptionID: UInt64
    ) {
        self.pipeline = pipeline
        self.subscriptionID = subscriptionID
    }

    public func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        pipeline?.cancel(subscriptionID: subscriptionID)
        pipeline = nil
    }

    isolated deinit {
        cancel()
    }
}

/// Context-owned UI request/cache layer over `ImageResource`.
///
/// This layer resolves source identity and coalesces registration. It does not
/// decode pixels: registrations feed the existing renderer-owned
/// `ImageDecodeQueue` when published. Resolving a file, `data:`, or remote
/// source reads its bytes off the main actor and its header for the image's
/// size, and is cached apart from registrations, so the same source at
/// another size, or measured with `resolve(_:)`, is read once.
@MainActor
public final class ImageRequestPipeline {
    public typealias Completion =
        @MainActor (ImageRequestResult) -> Void
    public typealias Diagnostic =
        @MainActor (ImageRequestFailure, ImageRequest) -> Void

    private struct CacheKey: Hashable {
        var source: ImageRequestSource
        var pixelWidth: UInt32
        var pixelHeight: UInt32
        var appearance: UInt8
        var iconThemeGeneration: UInt64
        var resourceGeneration: UInt64
    }

    private struct CacheEntry {
        var resource: ImageResource
        var cost: Int
        var access: UInt64
    }

    private struct NegativeEntry {
        var failure: ImageRequestFailure
        var expiration: UIClock.Instant
        var access: UInt64
    }

    private struct Subscriber {
        var request: ImageRequest
        var completion: Completion
    }

    private struct InFlight {
        var work: Task<Resolution, Never>
        var completionTask: Task<Void, Never>?
        var subscribers: [UInt64: Subscriber]
    }

    typealias Resolution = Result<ResolvedImageSource, ImageRequestFailure>

    private struct ResolvedEntry {
        var source: ResolvedImageSource
        var access: UInt64
    }

    private let resourceHostHandle: UInt64
    private let runtimeHost: LayerRuntimeHost
    private let resolver: ImageSourceResolver
    private var limits: ImageRequestCacheLimits
    private var cacheEpoch: UInt64 = 0
    private let diagnostic: Diagnostic
    private let clock: UIClock

    private var cache: [CacheKey: CacheEntry] = [:]
    private var negativeCache: [CacheKey: NegativeEntry] = [:]
    private var inFlight: [CacheKey: InFlight] = [:]
    private var keyBySubscription: [UInt64: CacheKey] = [:]
    private var cachedCost = 0
    private var resolved: [ImageRequestSource: ResolvedEntry] = [:]
    private var resolvedCost = 0
    private var resolving: [ImageRequestSource: Task<Resolution, Never>] = [:]
    private var nextAccess: UInt64 = 1
    private var nextSubscriptionID: UInt64 = 1
    private var resourceGeneration: UInt64 = 1
    private var isShutdown = false

    package init(
        resourceHostHandle: UInt64,
        runtimeHost: LayerRuntimeHost,
        clock: UIClock = .continuous,
        resolver: ImageSourceResolver = .directResourcesOnly,
        limits: ImageRequestCacheLimits = ImageRequestCacheLimits(),
        diagnostic: @escaping Diagnostic = { _, _ in }
    ) {
        self.resourceHostHandle = resourceHostHandle
        self.runtimeHost = runtimeHost
        self.clock = clock
        self.resolver = resolver
        self.limits = limits
        self.diagnostic = diagnostic
        cache.reserveCapacity(limits.maximumEntries)
        negativeCache.reserveCapacity(limits.maximumNegativeEntries)
        inFlight.reserveCapacity(limits.maximumInFlightRequests)
    }

    /// Fetches `.remote` sources. Without one, a remote request fails as
    /// unresolved. The owner of a transport installs it, as a React Native
    /// runtime installs its HTTP client for the context its views are in.
    public var remoteImageLoader: RemoteImageLoader?

    isolated deinit {
        shutdown()
    }

    /// Reads a file, `data:`, or remote source and its header, from the cache
    /// when it holds the source and a remote source's cache policy allows.
    /// Concurrent calls for one source share one read. An icon resolves per
    /// size through `request(_:completion:)` alone, and is invalid here.
    public func resolve(_ source: ImageRequestSource) async -> Result<
        ResolvedImageSource, ImageRequestFailure
    > {
        guard !isShutdown else { return .failure(.shutdown) }
        if case .icon = source { return .failure(.invalidRequest) }
        let identity = source.cacheIdentity
        let policy = source.cachePolicy
        if policy != .reload, var entry = resolved[identity] {
            entry.access = takeAccess()
            resolved[identity] = entry
            return .success(entry.source)
        }
        if policy == .cacheOnly { return .failure(.unresolved) }
        if let pending = resolving[identity] {
            let result = await pending.value
            return isShutdown ? .failure(.shutdown) : result
        }
        guard resolving.count < limits.maximumInFlightRequests else {
            return .failure(.capacityExceeded)
        }
        let epoch = cacheEpoch
        let loader = remoteImageLoader
        let work = Task.detached(priority: .userInitiated) {
            await Self.read(identity, loader: loader)
        }
        resolving[identity] = work
        let result = await work.value
        resolving[identity] = nil
        guard !isShutdown else { return .failure(.shutdown) }
        if epoch == cacheEpoch, case .success(let value) = result {
            insertResolved(value, for: identity)
        }
        return result
    }

    /// The source's resolution, when the pipeline holds it, without reading.
    public func cachedResolution(for source: ImageRequestSource) -> ResolvedImageSource? {
        resolved[source.cacheIdentity]?.source
    }

    @discardableResult
    public func request(
        _ request: ImageRequest,
        completion: @escaping Completion
    ) -> ImageRequestToken {
        guard !isShutdown else {
            complete(
                request,
                outcome: .failure(.shutdown),
                with: completion)
            return ImageRequestToken(pipeline: nil, subscriptionID: 0)
        }
        let key = cacheKey(for: request)
        guard key.pixelWidth > 0, key.pixelHeight > 0,
            resourceHostHandle != 0
        else {
            diagnostic(.invalidRequest, request)
            complete(
                request,
                outcome: .failure(.invalidRequest),
                with: completion)
            return ImageRequestToken(pipeline: nil, subscriptionID: 0)
        }

        let access = takeAccess()
        let policy = request.source.cachePolicy
        if policy != .reload, var entry = cache[key] {
            entry.access = access
            cache[key] = entry
            complete(
                request,
                outcome: .success(entry.resource),
                with: completion)
            return ImageRequestToken(pipeline: nil, subscriptionID: 0)
        }
        if policy != .reload, var negative = negativeCache[key] {
            if negative.expiration > clock.now {
                negative.access = access
                negativeCache[key] = negative
                complete(
                    request,
                    outcome: .failure(negative.failure),
                    with: completion)
                return ImageRequestToken(pipeline: nil, subscriptionID: 0)
            }
            negativeCache[key] = nil
        }

        let subscriptionID = takeSubscriptionID()
        let subscriber = Subscriber(
            request: request,
            completion: completion)
        keyBySubscription[subscriptionID] = key
        if var pending = inFlight[key] {
            pending.subscribers[subscriptionID] = subscriber
            inFlight[key] = pending
            return ImageRequestToken(
                pipeline: self,
                subscriptionID: subscriptionID)
        }

        guard inFlight.count < limits.maximumInFlightRequests else {
            keyBySubscription[subscriptionID] = nil
            diagnostic(.capacityExceeded, request)
            complete(
                request,
                outcome: .failure(.capacityExceeded),
                with: completion)
            return ImageRequestToken(pipeline: nil, subscriptionID: 0)
        }

        let work: Task<Resolution, Never>
        if case .icon = request.source {
            let query = ImageSourceQuery(
                source: request.source,
                targetPixelWidth: key.pixelWidth,
                targetPixelHeight: key.pixelHeight,
                appearance: request.appearance,
                iconThemeGeneration: request.iconThemeGeneration)
            let resolver = self.resolver
            work = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled,
                    let path = await resolver.resolve(query)
                else { return .failure(.unresolved) }
                return .success(ResolvedImageSource(content: .path(path), pixelSize: nil))
            }
        } else {
            let source = request.source
            work = Task { @MainActor [weak self] in
                guard let self else { return .failure(.shutdown) }
                return await self.resolve(source)
            }
        }
        inFlight[key] = InFlight(
            work: work,
            completionTask: nil,
            subscribers: [subscriptionID: subscriber])
        let epoch = cacheEpoch
        let completionTask = Task { @MainActor [weak self] in
            let resolution = await work.value
            guard !Task.isCancelled else { return }
            self?.finish(key: key, resolution: resolution, epoch: epoch)
        }
        inFlight[key]?.completionTask = completionTask
        return ImageRequestToken(
            pipeline: self,
            subscriptionID: subscriptionID)
    }

    /// Repartition the host budget without invalidating resources held by views.
    package func setCacheBudget(bytes: Int) {
        precondition(bytes >= 0)
        limits.maximumResolvedBytes = bytes / 3
        limits.maximumDecodedBytes = bytes - limits.maximumResolvedBytes
        while cachedCost > limits.maximumDecodedBytes && evictLeastRecentlyUsed() {}
        trimResolved(reserving: 0, entries: 0)
    }

    public func handleMemoryPressure() {
        cacheEpoch += 1
        cache.removeAll(keepingCapacity: true)
        negativeCache.removeAll(keepingCapacity: true)
        cachedCost = 0
        resolved.removeAll(keepingCapacity: true)
        resolvedCost = 0
    }

    /// Separates registrations from a replaced renderer/resource host
    /// generation. Outstanding work is cancelled because it names the old host.
    public func invalidateHostResources() {
        resourceGeneration &+= 1
        precondition(
            resourceGeneration != 0,
            "image resource generation exhausted")
        cancelInFlight(with: .cancelled)
        handleMemoryPressure()
    }

    public func shutdown() {
        guard !isShutdown else { return }
        isShutdown = true
        remoteImageLoader = nil
        cancelInFlight(with: .shutdown)
        for work in resolving.values { work.cancel() }
        resolving.removeAll()
        handleMemoryPressure()
    }

    public var cachedEntryCount: Int { cache.count }
    public var cachedDecodedByteCost: Int { cachedCost }
    public var negativeEntryCount: Int { negativeCache.count }
    public var inFlightRequestCount: Int { inFlight.count }
    public var consumerCount: Int { keyBySubscription.count }

    package func cancel(subscriptionID: UInt64) {
        guard
            let key = keyBySubscription.removeValue(
                forKey: subscriptionID),
            var pending = inFlight[key]
        else { return }
        pending.subscribers[subscriptionID] = nil
        if pending.subscribers.isEmpty {
            pending.work.cancel()
            pending.completionTask?.cancel()
            inFlight[key] = nil
        } else {
            inFlight[key] = pending
        }
    }

    private func finish(
        key: CacheKey,
        resolution: Resolution, epoch: UInt64
    ) {
        guard let pending = inFlight.removeValue(forKey: key) else {
            return
        }
        for subscriptionID in pending.subscribers.keys {
            keyBySubscription[subscriptionID] = nil
        }
        guard !isShutdown else { return }

        let representative = pending.subscribers.values.first?.request
        let outcome: Result<ImageResource, ImageRequestFailure> = resolution.flatMap { source in
            let decodeSize = Size(width: Double(key.pixelWidth), height: Double(key.pixelHeight))
            let resource: ImageResource? =
                switch source.content {
                case .path(let path):
                    ImageResource(
                        path: path, decodeSize: decodeSize,
                        resourceHostHandle: resourceHostHandle, runtimeHost: runtimeHost)
                case .encoded(let bytes):
                    ImageResource(
                        encoded: bytes, decodeSize: decodeSize,
                        resourceHostHandle: resourceHostHandle, runtimeHost: runtimeHost)
                }
            guard let resource else { return .failure(.registrationFailed) }
            resource.pixelSize = source.pixelSize
            return .success(resource)
        }
        switch outcome {
        case .success(let resource):
            if epoch == cacheEpoch { insert(resource, for: key) }
            for subscriber in pending.subscribers.values {
                complete(
                    subscriber.request,
                    outcome: .success(resource),
                    with: subscriber.completion)
            }
        case .failure(let failure):
            // Neither a busy resolver nor a cache-only miss establishes a bad source.
            if epoch == cacheEpoch, failure != .capacityExceeded,
                representative?.source.cachePolicy != .cacheOnly
            {
                insertNegative(failure, for: key)
            }
            if let representative {
                diagnostic(failure, representative)
            }
            for subscriber in pending.subscribers.values {
                complete(
                    subscriber.request,
                    outcome: .failure(failure),
                    with: subscriber.completion)
            }
        }
    }

    /// Reads `source`'s bytes, or for a file only as much as its header
    /// needs, and the header.
    private nonisolated static func read(
        _ source: ImageRequestSource,
        loader: RemoteImageLoader?
    ) async -> Resolution {
        switch source {
        case .resource(let string):
            guard !string.isEmpty else { return .failure(.unresolved) }
            if let uri = DataURI.parse(string) {
                return classify(.encoded(uri.bytes), header: EncodedImageHeader.read(uri.bytes))
            }
            return readFile(string)
        case .remote(let request):
            guard let loader else { return .failure(.unresolved) }
            guard let bytes = try? await loader.fetch(request), !bytes.isEmpty else {
                return .failure(.unresolved)
            }
            return classify(.encoded(bytes), header: EncodedImageHeader.read(bytes))
        case .icon:
            return .failure(.invalidRequest)
        }
    }

    /// Reads a file's header, growing the read until the header is complete:
    /// a JPEG's frame header can follow large metadata.
    private nonisolated static func readFile(_ path: String) -> Resolution {
        #if arch(wasm32)
        // A resource path has no ambient filesystem authority in a browser.
        return .failure(.unresolved)
        #else
        guard !path.utf8.contains(0) else { return .failure(.unresolved) }
        #if os(Android) || os(Linux)
        // Keep the descriptor local to this synchronous worker. Both libc
        // implementations support close-on-exec at open time.
        guard let handle = unsafe fopen(path, "rbe") else { return .failure(.unresolved) }
        defer { _ = unsafe fclose(handle) }
        #else
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return .failure(.unresolved)
        }
        defer { try? handle.close() }
        #endif
        var bytes: [UInt8] = []
        var chunk = 4_096
        while true {
            #if os(Android) || os(Linux)
            // The chunk is always positive, so storage exists. Each element
            // is one byte and fread initializes exactly the returned prefix.
            let data = unsafe [UInt8](unsafeUninitializedCapacity: chunk) { buffer, count in
                count = unsafe fread(buffer.baseAddress!, 1, chunk, handle)
            }
            guard unsafe ferror(handle) == 0 else { return .failure(.unresolved) }
            #else
            guard let data = try? handle.read(upToCount: chunk) else {
                return .failure(.unresolved)
            }
            #endif
            bytes.append(contentsOf: data)
            let header = EncodedImageHeader.read(bytes)
            if header != .incomplete || data.count < chunk {
                return classify(.path(path), header: header == .incomplete ? .unrecognized : header)
            }
            chunk = min(chunk * 4, 1 << 20)
        }
        #endif
    }

    private nonisolated static func classify(
        _ content: ResolvedImageSource.Content,
        header: EncodedImageHeader
    ) -> Resolution {
        switch header {
        case .raster(let width, let height):
            .success(
                ResolvedImageSource(
                    content: content,
                    pixelSize: Size(width: Double(width), height: Double(height))))
        case .vector:
            .success(ResolvedImageSource(content: content, pixelSize: nil))
        case .incomplete, .unrecognized:
            .failure(.undecodable)
        }
    }

    private func insertResolved(_ source: ResolvedImageSource, for key: ImageRequestSource) {
        let cost = source.byteCost
        if let previous = resolved.removeValue(forKey: key) {
            resolvedCost -= previous.source.byteCost
        }
        guard cost <= limits.maximumResolvedBytes else { return }
        trimResolved(reserving: cost, entries: 1)
        resolved[key] = ResolvedEntry(source: source, access: takeAccess())
        resolvedCost += cost
    }

    private func trimResolved(reserving cost: Int, entries: Int) {
        while resolvedCost > limits.maximumResolvedBytes - cost
            || resolved.count > limits.maximumEntries - entries,
            let oldest = resolved.min(by: { $0.value.access < $1.value.access })
        {
            resolvedCost -= oldest.value.source.byteCost
            resolved[oldest.key] = nil
        }
    }

    private func cacheKey(for request: ImageRequest) -> CacheKey {
        let scale = Double(request.backingScaleFactor.value)
        let isIcon: Bool
        switch request.source {
        case .resource, .remote:
            isIcon = false
        case .icon:
            isIcon = true
        }
        return CacheKey(
            source: request.source.cacheIdentity,
            pixelWidth: ImageResource.pixelBound(
                request.targetSize.width * scale),
            pixelHeight: ImageResource.pixelBound(
                request.targetSize.height * scale),
            appearance: isIcon && request.appearance == .dark ? 1 : 0,
            iconThemeGeneration:
                isIcon ? request.iconThemeGeneration : 0,
            resourceGeneration: resourceGeneration)
    }

    private func insert(_ resource: ImageResource, for key: CacheKey) {
        if let previous = cache.removeValue(forKey: key) {
            cachedCost -= previous.cost
        }
        negativeCache[key] = nil
        let cost = decodedCost(
            width: key.pixelWidth,
            height: key.pixelHeight)
        guard cost <= limits.maximumDecodedBytes else { return }
        while cache.count >= limits.maximumEntries
            || cachedCost > limits.maximumDecodedBytes - cost
        {
            guard evictLeastRecentlyUsed() else { break }
        }
        cache[key] = CacheEntry(
            resource: resource,
            cost: cost,
            access: takeAccess())
        cachedCost += cost
    }

    private func insertNegative(
        _ failure: ImageRequestFailure,
        for key: CacheKey
    ) {
        if negativeCache.count >= limits.maximumNegativeEntries,
            let oldest = negativeCache.min(by: {
                $0.value.access < $1.value.access
            })?.key
        {
            negativeCache[oldest] = nil
        }
        negativeCache[key] = NegativeEntry(
            failure: failure,
            expiration: clock.now.advanced(
                by: limits.negativeResultLifetime),
            access: takeAccess())
    }

    private func evictLeastRecentlyUsed() -> Bool {
        guard
            let oldest = cache.min(by: {
                $0.value.access < $1.value.access
            })
        else { return false }
        cachedCost -= oldest.value.cost
        cache[oldest.key] = nil
        return true
    }

    private func decodedCost(width: UInt32, height: UInt32) -> Int {
        let pixels = UInt64(width) * UInt64(height)
        let bytes = pixels.multipliedReportingOverflow(by: 4)
        guard !bytes.overflow else { return Int.max }
        return Int(clamping: bytes.partialValue)
    }

    private func cancelInFlight(with failure: ImageRequestFailure) {
        let pending = inFlight
        inFlight.removeAll(keepingCapacity: true)
        keyBySubscription.removeAll(keepingCapacity: true)
        for request in pending.values {
            request.work.cancel()
            request.completionTask?.cancel()
            for subscriber in request.subscribers.values {
                complete(
                    subscriber.request,
                    outcome: .failure(failure),
                    with: subscriber.completion)
            }
        }
    }

    private func complete(
        _ request: ImageRequest,
        outcome: ImageRequestOutcome,
        with completion: Completion
    ) {
        completion(
            ImageRequestResult(
                requestID: request.id,
                cancellationGeneration: request.cancellationGeneration,
                outcome: outcome))
    }

    private func takeAccess() -> UInt64 {
        let access = nextAccess
        nextAccess &+= 1
        precondition(nextAccess != 0, "image cache access generation exhausted")
        return access
    }

    private func takeSubscriptionID() -> UInt64 {
        let value = nextSubscriptionID
        nextSubscriptionID &+= 1
        precondition(
            nextSubscriptionID != 0,
            "image request subscription identity exhausted")
        return value
    }
}
