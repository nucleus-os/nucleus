import AndroidCore

/// A render looper's confined Swift object. Only the immutable channel
/// reference is read through a UI host's ID. Its arena stays on the UI thread.
public final class AndroidRenderHost {
    private let owner = AndroidOwnerThread()
    private var renderer: AndroidRenderOwner?

    /// Create on the looper that owns Choreographer and Vulkan.
    public init() {}

    /// Bind one generation. A zero generation retires the previous device.
    public func configure(_ hostID: Int64, _ generation: Int64) -> Bool {
        precondition(owner.isCurrent(operation: "AndroidRenderHost.configure"))
        renderer = nil
        guard generation != 0,
            let channel = AndroidHostRegistry.lookup(hostID)?.core.renderChannel
        else { return false }
        renderer = AndroidRenderOwner(channel: channel, generation: generation)
        return renderer != nil
    }

    /// Return the eventfd watched by the render looper until detach.
    public func wakeDescriptor() -> Int32 {
        precondition(owner.isCurrent(operation: "AndroidRenderHost.wakeDescriptor"))
        return renderer?.wakeDescriptor ?? -1
    }

    /// Whether the current surface has a correctly sized buffer or exhausted its render retry.
    public func redrawFinished() -> Bool {
        precondition(owner.isCurrent(operation: "AndroidRenderHost.redrawFinished"))
        return renderer?.redrawFinished ?? true
    }

    /// Render at the preferred timeline and report whether to request another callback.
    public func tick(_ presentation: Int64, _ deadline: Int64, _ interval: Int64) -> Bool {
        precondition(owner.isCurrent(operation: "AndroidRenderHost.tick"))
        return renderer?.tick(presentation, deadline, interval) ?? false
    }
}
