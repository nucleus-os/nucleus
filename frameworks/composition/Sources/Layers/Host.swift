package import BitmeadowComposition
package import BitmeadowGraphics
internal import BitmeadowSynchronization

/// Runtime registry of the host-protocol references that Layers
/// reaches for at call sites (paint/image registration, lifecycle ops,
/// context id allocation).
///
/// The assembly module (`AppHostBundle`) installs an instance at
/// compositor startup. Tests can install a mock instance directly via
/// a concrete host graph without involving the assembly layer.
///
/// Layers imports graphics and composition protocols but never `AppHostBundle` (the production
/// assembly). The dep direction is core → protocols ← assembly.
@MainActor
package struct Host: Sendable {
    package let imageRegistrar: any ImageRegistrar
    package let paintContentRegistrar: any PaintContentRegistrar
    package let runtimeEffectRegistrar: any RuntimeEffectRegistrar
    /// Binds client surfaces for layers to show.
    package let clientSurfaceBinder: any ClientSurfaceBinder
    package let contextIDAllocator: any ContextIDAllocator
    package let implicitActionRegistrar: any ImplicitActionRegistrar

    package init(
        imageRegistrar: any ImageRegistrar,
        paintContentRegistrar: any PaintContentRegistrar,
        runtimeEffectRegistrar: any RuntimeEffectRegistrar,
        clientSurfaceBinder: any ClientSurfaceBinder,
        contextIDAllocator: any ContextIDAllocator,
        implicitActionRegistrar: any ImplicitActionRegistrar
    ) {
        self.imageRegistrar = imageRegistrar
        self.paintContentRegistrar = paintContentRegistrar
        self.runtimeEffectRegistrar = runtimeEffectRegistrar
        self.clientSurfaceBinder = clientSurfaceBinder
        self.contextIDAllocator = contextIDAllocator
        self.implicitActionRegistrar = implicitActionRegistrar
    }
}

package struct LifecycleHost: Sendable {
    package let imageLifecycle: any ImageLifecycle
    package let paintContentLifecycle: any PaintContentLifecycle
    package let runtimeEffectLifecycle: any RuntimeEffectLifecycle
    package let snapshotLifecycle: any SnapshotLifecycle
    /// Keeps bound client surfaces while layer content names them.
    package let clientSurfaceLifecycle: any ClientSurfaceLifecycle
    package let contextIDAllocator: any ContextIDAllocator

    package init(
        imageLifecycle: any ImageLifecycle,
        paintContentLifecycle: any PaintContentLifecycle,
        runtimeEffectLifecycle: any RuntimeEffectLifecycle,
        snapshotLifecycle: any SnapshotLifecycle,
        clientSurfaceLifecycle: any ClientSurfaceLifecycle,
        contextIDAllocator: any ContextIDAllocator
    ) {
        self.imageLifecycle = imageLifecycle
        self.paintContentLifecycle = paintContentLifecycle
        self.runtimeEffectLifecycle = runtimeEffectLifecycle
        self.snapshotLifecycle = snapshotLifecycle
        self.clientSurfaceLifecycle = clientSurfaceLifecycle
        self.contextIDAllocator = contextIDAllocator
    }
}

/// Concrete host services carried by a commit sink and therefore by every
/// layers context. Lifecycle conformers are retained by resource values instead
/// of being rediscovered from a mutable process registry during deinit.
@MainActor
package final class LayerRuntimeHost: ~Sendable {
    package let operations: Host
    package let presentationCompletions: PresentationCompletionRegistry
    package nonisolated let lifecycle: LifecycleHost
    package nonisolated let resourceLifetime: LayerResourceLifetime

    package init(
        operations: Host,
        lifecycle: LifecycleHost,
        presentationCompletions: PresentationCompletionRegistry =
            PresentationCompletionRegistry()
    ) {
        self.operations = operations
        self.presentationCompletions = presentationCompletions
        self.lifecycle = lifecycle
        self.resourceLifetime = LayerResourceLifetime(lifecycle: lifecycle)
    }
}

package final class LayerResourceLifetime: Sendable {
    package let lifecycle: LifecycleHost

    package init(lifecycle: LifecycleHost) {
        self.lifecycle = lifecycle
    }
}

// MARK: - In-memory host

/// In-memory layers-host conformers for tools and tests that need to exercise
/// `PaintContent.register`, `ClientSurfaceContent.bind`, or `Context`
/// reserve/release without wiring a
/// real `RenderServer`. Tests opt in by calling
/// `LayerRuntimeHost.inMemory()` in their setup.
private final class InMemoryIdentityAllocator: Sendable {
    private let identifiers = Lock((nextHandle: UInt64(1), nextContextID: UInt32(2)))

    func nextHandleValue() -> UInt64 {
        identifiers.withLock {
            let value = $0.nextHandle
            $0.nextHandle &+= 1
            precondition($0.nextHandle != 0, "in-memory resource identity exhausted")
            return value
        }
    }

    func nextContextIDValue() -> UInt32 {
        identifiers.withLock {
            let value = $0.nextContextID
            $0.nextContextID &+= 1
            precondition($0.nextContextID != 0, "in-memory context identity exhausted")
            return value
        }
    }
}

private final class InMemoryImageRegistrar: ImageRegistrar {
    private let identities: InMemoryIdentityAllocator

    init(identities: InMemoryIdentityAllocator) {
        self.identities = identities
    }

    func register(path: String, maxWidth: UInt32, maxHeight: UInt32) throws(ImageRegistrationError)
        -> UInt64
    {
        return identities.nextHandleValue()
    }

    func register(
        encoded: [UInt8], maxWidth: UInt32, maxHeight: UInt32
    ) throws(ImageRegistrationError) -> UInt64 {
        return identities.nextHandleValue()
    }

    func register(
        pixels: [UInt8], width: UInt32, height: UInt32, rowStride: UInt32,
        order: PixelChannelOrder, isPremultiplied: Bool
    ) throws(ImageRegistrationError) -> UInt64 {
        return identities.nextHandleValue()
    }
}

private final class InMemoryPaintContentRegistrar: PaintContentRegistrar {
    private let identities: InMemoryIdentityAllocator

    init(identities: InMemoryIdentityAllocator) {
        self.identities = identities
    }

    func register(
        resourceHostHandle: UInt64,
        width: Float,
        height: Float,
        commands: [BitmeadowGraphics.PaintCommand],
        payload: [UInt8],
        anchor: PaintAnchor?,
        resources: [any AnyObject & Sendable]
    ) throws(PaintContentRegistrationError) -> UInt64 {
        return identities.nextHandleValue()
    }
}

private final class InMemoryRuntimeEffectRegistrar: RuntimeEffectRegistrar {
    private let identities: InMemoryIdentityAllocator

    init(identities: InMemoryIdentityAllocator) {
        self.identities = identities
    }

    func register(sksl: String) throws(RuntimeEffectRegistrationError) -> UInt64 {
        guard !sksl.isEmpty else { throw RuntimeEffectRegistrationError.invalidArgument }
        return identities.nextHandleValue()
    }
}

private final class InMemoryClientSurfaceBinder: ClientSurfaceBinder {
    func bind(clientSurfaceID: UInt64) throws(ClientSurfaceBindError) -> UInt64 {
        if clientSurfaceID == 0 { throw .invalidArgument }
        return clientSurfaceID
    }
}

private final class InMemoryContextIDAllocator: ContextIDAllocator {
    private let identities: InMemoryIdentityAllocator

    init(identities: InMemoryIdentityAllocator) {
        self.identities = identities
    }

    func reserve() throws(ContextIDError) -> UInt32 {
        return identities.nextContextIDValue()
    }

    func release(_ id: UInt32) {}
}

private final class InMemoryImplicitActionRegistrar: ImplicitActionRegistrar {
    func register(rows: Span<BitmeadowComposition.ImplicitActionRow>) {}
}

private final class InMemoryImageLifecycle: ImageLifecycle {
    func retain(resourceHostHandle: UInt64, handle: UInt64) {}
    func release(resourceHostHandle: UInt64, handle: UInt64) {}
}

private final class InMemoryRuntimeEffectLifecycle: RuntimeEffectLifecycle {
    func retain(handle: UInt64) {}
    func release(handle: UInt64) {}
}

private final class InMemoryPaintContentLifecycle: PaintContentLifecycle {
    func retain(resourceHostHandle: UInt64, handle: UInt64) {}
    func release(resourceHostHandle: UInt64, handle: UInt64) {}
}

private final class InMemorySnapshotLifecycle: SnapshotLifecycle {
    func retain(resourceHostHandle: UInt64, handle: UInt64) {}
    func release(resourceHostHandle: UInt64, handle: UInt64) {}
}

private final class InMemoryClientSurfaceLifecycle: ClientSurfaceLifecycle {
    func retain(handle: UInt64) {}
    func release(handle: UInt64) {}
}

@MainActor
extension LayerRuntimeHost {
    package static func inMemory() -> LayerRuntimeHost {
        let identities = InMemoryIdentityAllocator()
        let allocator = InMemoryContextIDAllocator(identities: identities)
        return LayerRuntimeHost(
            operations: Host(
                imageRegistrar: InMemoryImageRegistrar(identities: identities),
                paintContentRegistrar: InMemoryPaintContentRegistrar(
                    identities: identities),
                runtimeEffectRegistrar: InMemoryRuntimeEffectRegistrar(
                    identities: identities),
                clientSurfaceBinder: InMemoryClientSurfaceBinder(),
                contextIDAllocator: allocator,
                implicitActionRegistrar: InMemoryImplicitActionRegistrar()),
            lifecycle: LifecycleHost(
                imageLifecycle: InMemoryImageLifecycle(),
                paintContentLifecycle: InMemoryPaintContentLifecycle(),
                runtimeEffectLifecycle: InMemoryRuntimeEffectLifecycle(),
                snapshotLifecycle: InMemorySnapshotLifecycle(),
                clientSurfaceLifecycle: InMemoryClientSurfaceLifecycle(),
                contextIDAllocator: allocator))
    }
}
