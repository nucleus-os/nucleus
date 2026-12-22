internal import NucleusGraphics

package enum LayerContent: Sendable, Equatable {
    case none
    case paint(PaintContent)
    case external(ClientSurfaceContent)
    case snapshot(SnapshotContent)

    package static func == (lhs: LayerContent, rhs: LayerContent) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none):
            true
        case (.paint(let lhs), .paint(let rhs)):
            lhs.handle == rhs.handle && lhs.resourceHostHandle == rhs.resourceHostHandle
        case (.external(let lhs), .external(let rhs)):
            lhs.handle == rhs.handle
        case (.snapshot(let lhs), .snapshot(let rhs)):
            lhs.handle == rhs.handle && lhs.resourceHostHandle == rhs.resourceHostHandle
        default:
            false
        }
    }

    package func retainHandle() {
        switch self {
        case .paint(let content):
            guard content.handle != 0, content.resourceHostHandle != 0 else { return }
            content.resourceLifetime?.lifecycle.paintContentLifecycle.retain(
                resourceHostHandle: content.resourceHostHandle, handle: content.handle)
        case .external(let content):
            guard content.handle != 0 else { return }
            content.resourceLifetime?.lifecycle.clientSurfaceLifecycle.retain(
                handle: content.handle)
        case .snapshot(let content):
            guard content.handle != 0, content.resourceHostHandle != 0 else { return }
            content.resourceLifetime?.lifecycle.snapshotLifecycle.retain(
                resourceHostHandle: content.resourceHostHandle, handle: content.handle)
        case .none:
            break
        }
    }

    package func releaseHandle() {
        switch self {
        case .paint(let content):
            guard content.handle != 0, content.resourceHostHandle != 0 else { return }
            content.resourceLifetime?.lifecycle.paintContentLifecycle.release(
                resourceHostHandle: content.resourceHostHandle, handle: content.handle)
        case .external(let content):
            guard content.handle != 0 else { return }
            content.resourceLifetime?.lifecycle.clientSurfaceLifecycle.release(
                handle: content.handle)
        case .snapshot(let content):
            guard content.handle != 0, content.resourceHostHandle != 0 else { return }
            content.resourceLifetime?.lifecycle.snapshotLifecycle.release(
                resourceHostHandle: content.resourceHostHandle, handle: content.handle)
        case .none:
            break
        }
    }
}

package final class PaintContent: Sendable {
    package let handle: UInt64
    package let resourceHostHandle: UInt64
    package let resourceLifetime: LayerResourceLifetime?

    package init(
        handle: UInt64, resourceHostHandle: UInt64,
        resourceLifetime: LayerResourceLifetime? = nil,
        retain: Bool = true
    ) {
        self.handle = handle
        self.resourceHostHandle = resourceHostHandle
        self.resourceLifetime = resourceLifetime
        if retain && handle != 0 && resourceHostHandle != 0 {
            resourceLifetime?.lifecycle.paintContentLifecycle.retain(
                resourceHostHandle: resourceHostHandle, handle: handle)
        }
    }

    deinit {
        if handle != 0 && resourceHostHandle != 0 {
            resourceLifetime?.lifecycle.paintContentLifecycle.release(
                resourceHostHandle: resourceHostHandle, handle: handle)
        }
    }

    @MainActor
    package static func register(
        _ commands: [PaintCommand], payload: [UInt8] = [],
        width: Float, height: Float,
        resources: [any AnyObject & Sendable] = [], in context: Context
    ) throws(LayerError) -> PaintContent {
        try register(
            commands, payload: payload, width: width, height: height, resources: resources,
            resourceHostHandle: context.commitSink.resourceHostHandle,
            runtimeHost: context.runtimeHost)
    }

    @MainActor
    private static func register(
        _ commands: [PaintCommand], payload: [UInt8],
        width: Float, height: Float,
        resources: [any AnyObject & Sendable],
        resourceHostHandle: UInt64,
        runtimeHost: LayerRuntimeHost
    ) throws(LayerError) -> PaintContent {
        let registrar = runtimeHost.operations.paintContentRegistrar
        let handle: UInt64
        do {
            // The host retains both arrays: the recording is not copied.
            handle = try registrar.register(
                resourceHostHandle: resourceHostHandle,
                width: width,
                height: height,
                commands: commands,
                payload: payload,
                resources: resources)
        } catch {
            throw paintContentLayerError(from: error)
        }
        return PaintContent(
            handle: handle,
            resourceHostHandle: resourceHostHandle,
            resourceLifetime: runtimeHost.resourceLifetime,
            retain: false)
    }
}

private func paintContentLayerError(from err: PaintContentRegistrationError) -> LayerError {
    switch err {
    case .invalidHandle:
        return .invalidHandle(detail: "register paint content: invalid resource host handle")
    case .invalidArgument:
        return .invalidArgument(detail: "register paint content: missing commands pointer")
    case .outOfMemory:
        return .outOfMemory
    }
}

package final class SnapshotContent: Sendable {
    package let handle: UInt64
    package let resourceHostHandle: UInt64
    package let resourceLifetime: LayerResourceLifetime?

    package init(
        handle: UInt64, resourceHostHandle: UInt64,
        resourceLifetime: LayerResourceLifetime? = nil
    ) {
        self.handle = handle
        self.resourceHostHandle = resourceHostHandle
        self.resourceLifetime = resourceLifetime
        // The transition and its layer content can disappear in either order.
        // Each owns a reference independent of any queued layer mutations.
        if handle != 0 && resourceHostHandle != 0 {
            resourceLifetime?.lifecycle.snapshotLifecycle.retain(
                resourceHostHandle: resourceHostHandle, handle: handle)
        }
    }

    deinit {
        if handle != 0 && resourceHostHandle != 0 {
            resourceLifetime?.lifecycle.snapshotLifecycle.release(
                resourceHostHandle: resourceHostHandle, handle: handle)
        }
    }

}

/// Layer content that shows a client surface: pixels a client or the
/// compositor owns outside the layer tree. It keeps the surface bound until
/// the last reference to it goes.
package final class ClientSurfaceContent: Sendable {
    /// The handle the host bound the surface under. Zero shows nothing.
    package let handle: UInt64
    package let resourceLifetime: LayerResourceLifetime?

    /// Content for a surface already bound as `handle`. With `retain`, it
    /// takes its own claim on the surface through `resourceLifetime`.
    package init(
        handle: UInt64,
        resourceLifetime: LayerResourceLifetime? = nil,
        retain: Bool = true
    ) {
        self.handle = handle
        self.resourceLifetime = resourceLifetime
        if retain && handle != 0 {
            resourceLifetime?.lifecycle.clientSurfaceLifecycle.retain(handle: handle)
        }
    }

    deinit {
        if handle != 0 {
            resourceLifetime?.lifecycle.clientSurfaceLifecycle.release(handle: handle)
        }
    }

    /// Bind the client surface `id` through the context's host. Zero is
    /// reserved and throws.
    @MainActor
    package static func bind(
        id: UInt64, in context: Context
    ) throws(LayerError) -> ClientSurfaceContent {
        let binder = context.runtimeHost.operations.clientSurfaceBinder
        do {
            let handle = try binder.bind(clientSurfaceID: id)
            return ClientSurfaceContent(
                handle: handle,
                resourceLifetime: context.runtimeHost.resourceLifetime,
                retain: false)
        } catch let err {
            switch err {
            case .invalidArgument:
                throw LayerError.invalidArgument(detail: "bind client surface: zero id is reserved")
            }
        }
    }
}
