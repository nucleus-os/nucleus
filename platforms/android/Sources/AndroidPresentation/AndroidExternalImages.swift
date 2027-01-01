internal import Android
internal import AndroidImages
internal import Dispatch
internal import BitmeadowSynchronization
internal import BitmeadowUI
internal import RendererVulkan
internal import Vulkan

/// One frame an application lent the window. It goes back once nothing holds
/// it: not the published scene, and no submission that samples it.
final class AndroidLentImage: Sendable {
    let id: UInt64
    let buffer: HardwareBuffer
    private let ready: Int32?
    private let onRelease: @MainActor @Sendable () -> Void

    /// Nil when the process has no descriptor left for the sync file.
    init?(_ frame: HardwareBufferFrame, id: UInt64) {
        if let file = unsafe frame.ready {
            let copy = fcntl(file, F_DUPFD_CLOEXEC, 0)
            guard copy >= 0 else { return nil }
            ready = copy
        } else {
            ready = nil
        }
        self.id = id
        unsafe buffer = HardwareBuffer(
            acquiring: frame.buffer, width: frame.width, height: frame.height)
        unsafe onRelease = frame.onRelease
    }

    deinit {
        if let ready { close(ready) }
        DispatchQueue.main.async { [onRelease] in onRelease() }
    }

    /// The renderer keeps this frame until `giveBack` or the client image goes.
    var client: VulkanClientImage {
        VulkanClientImage(buffer: buffer, ready: ready) { withExtendedLifetime(self) {} }
    }
}

/// What applications show in their views, from the UI to the renderer. It
/// outlives each Android surface, so a new one shows the same frames.
package final class AndroidImageStore: Sendable {
    private struct State {
        /// Nil releases the surface.
        var staged: [UInt64: AndroidLentImage?] = [:]
        var published: [UInt64: AndroidLentImage] = [:]
        var device = AndroidWindowDeviceState.pending
    }
    private let state = Lock(State())

    package init() {}

    var device: AndroidWindowDeviceState { state.withLock { $0.device } }

    /// The renderer opened a device, on the render thread.
    func opened(_ device: AndroidWindowDeviceState) { state.withLock { $0.device = device } }

    /// Show `image` with the next scene the UI publishes.
    func stage(_ image: AndroidLentImage?, on surface: UInt64) {
        let displaced = state.withLock { $0.staged.updateValue(image, forKey: surface) }
        withExtendedLifetime(displaced) {}
    }

    /// The scene that shows the staged frames is published. The caller drops
    /// the frames it replaces outside its own lock.
    package func publish() -> AndroidDisplacedImages {
        state.withLock { state in
            var displaced: [AndroidLentImage] = []
            for (surface, image) in state.staged {
                if let old = state.published.removeValue(forKey: surface) { displaced.append(old) }
                state.published[surface] = image
            }
            state.staged = [:]
            return AndroidDisplacedImages(images: displaced)
        }
    }

    package var published: AndroidPublishedImages {
        AndroidPublishedImages(images: state.withLock { $0.published })
    }
}

/// Frames that new ones replaced.
package struct AndroidDisplacedImages: Sendable {
    let images: [AndroidLentImage]
}

/// The frame each surface shows in one published scene.
package struct AndroidPublishedImages: Sendable {
    let images: [UInt64: AndroidLentImage]
}

@MainActor
final class AndroidExternalImages: HardwareBufferImageService {
    private let store: AndroidImageStore
    private var nextID: UInt64 = 1
    private var nextFrame: UInt64 = 1

    init(store: AndroidImageStore) { self.store = store }

    var device: AndroidWindowDeviceState { store.device }

    func makeSurface() -> UInt64 {
        defer { nextID += 1 }
        return nextID
    }

    func releaseSurface(_ surfaceID: UInt64) {
        guard surfaceID != 0 else { return }
        store.stage(nil, on: surfaceID)
    }

    func present(_ frame: HardwareBufferFrame, on surfaceID: UInt64) -> Bool {
        guard surfaceID != 0, let image = unsafe AndroidLentImage(frame, id: nextFrame) else {
            return false
        }
        nextFrame += 1
        store.stage(image, on: surfaceID)
        return true
    }
}
