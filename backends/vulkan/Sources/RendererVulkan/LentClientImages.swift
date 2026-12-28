// Images an application draws on a device of its own and lends the window.
// Android's hardware buffers and Windows' shared images both arrive as memory
// Vulkan imports, with a semaphore for when drawing completed.

#if os(Android) || os(Windows)
import NucleusRendering
package import Renderer
import SkiaGraphiteBridge
package import Vulkan
package import VulkanC

/// A semaphore that signals once an application's drawing completes. One
/// submission waits for it, and it lives until that submission completes.
@safe package final class VulkanLentAcquire {
    private let owned: VkOwned<VK.Semaphore>
    var semaphore: VK.Semaphore { owned.handle }

    package init(consuming semaphore: consuming VkOwned<VK.Semaphore>) {
        owned = semaphore
    }
}

/// One frame an application lent the window.
@safe package struct VulkanClientImage {
    package let width: Int
    package let height: Int
    package let format: VkFormat
    /// The allocation's address, which stays its own while an import of it
    /// lives, since the import keeps the allocation.
    let identity: UInt
    /// Import the allocation as an image that is sampled.
    let makeImage: (VulkanDeviceLifetime) -> VkOwnedImageBox?
    /// What the first submission that samples the frame waits for.
    let makeAcquire: (VulkanDeviceLifetime) -> VulkanLentAcquire?
    /// Return the frame. No submission samples it any more.
    let giveBack: () -> Void

    package init(
        width: Int, height: Int, format: VkFormat, identity: UInt,
        makeImage: @escaping (VulkanDeviceLifetime) -> VkOwnedImageBox?,
        makeAcquire: @escaping (VulkanDeviceLifetime) -> VulkanLentAcquire?,
        giveBack: @escaping () -> Void
    ) {
        self.width = width
        self.height = height
        self.format = format
        self.identity = identity
        self.makeImage = makeImage
        self.makeAcquire = makeAcquire
        self.giveBack = giveBack
    }
}

/// The frames one device shows, from their import until the last submission
/// that sampled them completes. The render thread owns it.
@safe final class LentClientImages {
    static let usage: VK.ImageUsageFlags = [.sampledBit]
    /// The owner of a lent image between the window's uses of it.
    #if os(Android)
    private static let lender = VK_QUEUE_FAMILY_FOREIGN_EXT
    #else
    private static let lender = VK_QUEUE_FAMILY_EXTERNAL
    #endif

    /// An application's allocation as this device knows it. Importing one
    /// costs driver calls, and an application lends the same few in turn.
    @safe private final class Import {
        let identity: UInt
        let shared: SharedImage
        /// Graphite's wrap, for the context that made it.
        var sampled: nucleus.skia.Image?

        init(_ client: VulkanClientImage, _ image: VkOwnedImageBox) {
            identity = client.identity
            shared = SharedImage(
                image, width: UInt32(client.width), height: UInt32(client.height),
                format: client.format)
        }
    }

    private struct Shown {
        let source: Import
        var acquire: VulkanLentAcquire?
        let giveBack: () -> Void
    }

    private let device: VulkanDeviceLifetime
    private var shown: [UInt64: Shown] = [:]
    private var retired: [(serial: UInt64, clientSurfaceID: UInt64, image: Shown)] = []
    private var acquires: [(serial: UInt64, acquire: VulkanLentAcquire)] = []
    /// Each client surface's allocations, the most recently shown last.
    private var imports: [UInt64: [Import]] = [:]
    /// As many as an application lends in turn. An older one, of before a
    /// resize, goes.
    private static let importsPerSurface = 3

    init(device: VulkanDeviceLifetime) { self.device = device }

    // MARK: Showing

    /// The image `clientSurfaceID` shows, and what the next submission to sample
    /// it waits for.
    func image(on clientSurfaceID: UInt64) -> SharedImage? { shown[clientSurfaceID]?.source.shared }
    func acquire(of clientSurfaceID: UInt64) -> VulkanLentAcquire? {
        shown[clientSurfaceID]?.acquire
    }

    func show(
        _ client: VulkanClientImage, on clientSurfaceID: UInt64, recorder: nucleus.skia.Recorder,
        retiringPreviousAt serial: UInt64
    ) -> nucleus.skia.Image? {
        guard let source = source(of: client, for: clientSurfaceID),
            let sampled = unsafe sampledImage(of: source, recorder: recorder),
            let acquire = client.makeAcquire(device)
        else { return nil }
        retire(clientSurfaceID, at: serial)
        shown[clientSurfaceID] = Shown(source: source, acquire: acquire, giveBack: client.giveBack)
        return unsafe sampled
    }

    private func source(of client: VulkanClientImage, for clientSurfaceID: UInt64) -> Import? {
        var known = imports.removeValue(forKey: clientSurfaceID) ?? []
        defer { imports[clientSurfaceID] = known }
        if let index = known.firstIndex(where: { $0.identity == client.identity }) {
            let source = known.remove(at: index)
            known.append(source)
            return source
        }
        guard let image = client.makeImage(device) else { return nil }
        let source = Import(client, image)
        known.append(source)
        // A frame still shown holds its own reference to a forgotten import.
        known.removeFirst(max(0, known.count - Self.importsPerSurface))
        return source
    }

    /// Each recording that samples the image acquires it from the
    /// application's device, and its submission returns it in GENERAL.
    private func sampledImage(
        of source: Import, recorder: nucleus.skia.Recorder
    ) -> nucleus.skia.Image? {
        if let sampled = unsafe source.sampled { return unsafe sampled }
        let wrapped = unsafe recorder.wrapBackendImage(
            ScanoutSurface.descriptor(
                ScanoutImageParams(
                    image: source.shared.image.handle.raw, memory: nil, allocSize: 0,
                    width: source.shared.width, height: source.shared.height,
                    format: source.shared.format, tiling: VK_IMAGE_TILING_OPTIMAL,
                    initialLayout: VK_IMAGE_LAYOUT_GENERAL, usageFlags: Self.usage,
                    queueFamilyIndex: Self.lender, hasAlpha: true)))
        guard unsafe wrapped.isValid() else { return nil }
        unsafe source.sampled = unsafe wrapped
        return unsafe wrapped
    }

    // MARK: Submission

    /// The opaque bit patterns of what a submission sampling
    /// `clientSurfaceIDs` waits for.
    func waits(for clientSurfaceIDs: [UInt64]) -> [UInt64] {
        clientSurfaceIDs.compactMap { id in
            guard let acquire = shown[id]?.acquire else { return nil }
            return unsafe UInt64(UInt(bitPattern: UnsafeMutableRawPointer(acquire.semaphore.raw)))
        }
    }

    /// A submission consumed those waits.
    func didSubmit(_ clientSurfaceIDs: [UInt64], at serial: UInt64) {
        for id in clientSurfaceIDs {
            guard let acquire = shown[id]?.acquire else { continue }
            shown[id]?.acquire = nil
            acquires.append((serial, acquire))
        }
    }

    // MARK: Retirement

    var isRetiring: Bool { !retired.isEmpty || !acquires.isEmpty }

    func retire(_ clientSurfaceID: UInt64, at serial: UInt64) {
        guard let image = shown.removeValue(forKey: clientSurfaceID) else { return }
        retired.append((serial, clientSurfaceID, image))
    }

    func release(_ clientSurfaceID: UInt64, at serial: UInt64) {
        retire(clientSurfaceID, at: serial)
        imports[clientSurfaceID] = nil
    }

    func release(completedThrough completed: UInt64) -> [UInt64] {
        func isComplete(_ serial: UInt64) -> Bool {
            ClientResourceRetirement(submissionSerial: serial)
                .isComplete(completedSubmissionSerial: completed)
        }
        acquires.removeAll { isComplete($0.serial) }
        let finished = retired.filter { isComplete($0.serial) }
        retired.removeAll { isComplete($0.serial) }
        for entry in finished { entry.image.giveBack() }
        return finished.map(\.clientSurfaceID)
    }

    /// The caller has waited for the GPU, so nothing still samples them.
    func releaseAll() -> [UInt64] {
        let all = retired.map { ($0.clientSurfaceID, $0.image) } + shown.map { ($0.key, $0.value) }
        retired.removeAll()
        shown.removeAll()
        acquires.removeAll()
        imports.removeAll()
        for (_, image) in all { image.giveBack() }
        return all.map(\.0)
    }

    // MARK: Context replacement

    func forgetWraps() {
        for source in imports.values.joined() { unsafe source.sampled = nil }
        for image in shown.values { unsafe image.source.sampled = nil }
        for entry in retired { unsafe entry.image.source.sampled = nil }
    }

    func wrap(for recorder: nucleus.skia.Recorder) -> [ClientSurfaceWrap] {
        shown.compactMap { id, image in
            guard let sampled = unsafe sampledImage(of: image.source, recorder: recorder) else {
                return nil
            }
            return unsafe ClientSurfaceWrap(
                clientSurfaceID: id, image: sampled, width: image.source.shared.width,
                height: image.source.shared.height)
        }
    }
}

extension VulkanRenderGPU {
    /// The identifier of the GPU this device draws on, for an application to
    /// open. Nil when the device cannot show the images one draws.
    package var lentImageDeviceUUID: [UInt8]? {
        guard showsLentImages,
            let getProperties = unsafe device.instance.dispatch.vkGetPhysicalDeviceProperties2
        else { return nil }
        #if os(Windows)
        guard device.sharesImages else { return nil }
        #endif
        var identity = unsafe VkPhysicalDeviceIDProperties()
        var properties = unsafe VkPhysicalDeviceProperties2()
        unsafe VK.withOutput(&properties, &identity) {
            unsafe getProperties(device.physicalDevice, $0.pointer)
        }
        return withUnsafeBytes(of: unsafe identity.deviceUUID) { unsafe Array($0) }
    }

    // MARK: For a composer

    /// What `clientSurfaceID` shows, for a composer to sample; nil when it
    /// shows nothing.
    package func composerClient(_ clientSurfaceID: UInt64) -> ComposerClient? {
        lentImages.image(on: clientSurfaceID).map { .lent($0, nil) }
    }

    /// The semaphore that the next submission to sample `clientSurfaceID` waits
    /// for, and what keeps it.
    package func composerAcquire(
        _ clientSurfaceID: UInt64
    ) -> (semaphore: VK.Semaphore, owner: AnyObject)? {
        lentImages.acquire(of: clientSurfaceID).map { ($0.semaphore, $0) }
    }

    /// A composer's submission of `serial` waited for those semaphores of
    /// `clientSurfaceIDs`.
    package func composerDidAcquire(_ clientSurfaceIDs: [UInt64], at serial: UInt64) {
        lentImages.didSubmit(clientSurfaceIDs, at: serial)
    }

    // MARK: Client surfaces

    package func hasPendingAcquire(forClientSurface clientSurfaceID: UInt64) -> Bool {
        lentImages.acquire(of: clientSurfaceID) != nil
    }

    package func importClientImage(
        _ image: VulkanClientImage, forClientSurface clientSurfaceID: UInt64,
        recorder: nucleus.skia.Recorder, retiringPreviousAt previousRetirementSerial: UInt64
    ) -> nucleus.skia.Image? {
        unsafe lentImages.show(
            image, on: clientSurfaceID, recorder: recorder,
            retiringPreviousAt: previousRetirementSerial)
    }

    package func retireClientImage(
        forClientSurface clientSurfaceID: UInt64, at submissionSerial: UInt64
    ) {
        lentImages.retire(clientSurfaceID, at: submissionSerial)
    }

    package func releaseClientSurface(_ clientSurfaceID: UInt64, at submissionSerial: UInt64) {
        lentImages.release(clientSurfaceID, at: submissionSerial)
    }

    package func wrapClientSurfaces(for recorder: nucleus.skia.Recorder) -> [ClientSurfaceWrap] {
        unsafe lentImages.wrap(for: recorder)
    }

    /// Whether a replaced image still waits for the submission that sampled
    /// it last.
    package var hasRetiringClientImages: Bool { lentImages.isRetiring }

    package func releaseResources(completedThrough completedSerial: UInt64) -> [UInt64] {
        lentImages.release(completedThrough: completedSerial)
    }

    package func releaseAllClientResources() -> [UInt64] { lentImages.releaseAll() }
}
#endif
