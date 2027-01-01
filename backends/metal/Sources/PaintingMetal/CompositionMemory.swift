internal import FrameExecution
internal import Metal

/// One spare for the next resize on this device. Metal can keep the same
/// allocation resident while a sequence of exact-size textures uses it.
/// A heap backs one live image at a time. No aliasing or GPU waits.
final class CompositionMemory: CompositionReuse {
    typealias Image = any MTLTexture

    private let device: any MTLDevice
    private let storage: ImageStorage
    private var spare: (heap: any MTLHeap, lease: ImageStorage.Lease)?
    private var returned = false

    init(device: any MTLDevice, storage: ImageStorage) {
        self.device = device
        self.storage = storage
    }

    static func descriptor(_ size: CompositionFormat, usage: MTLTextureUsage)
        -> MTLTextureDescriptor
    {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: size.range == .standard ? .bgra8Unorm : .rgba16Float,
            width: Int(size.width), height: Int(size.height), mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = usage
        return descriptor
    }

    func replacement(_ format: CompositionFormat) -> (image: Image, lease: ImageStorage.Lease)? {
        let texture = Self.descriptor(format, usage: [.renderTarget, .shaderRead])
        let requirement = device.heapTextureSizeAndAlign(descriptor: texture)
        let limit = Int(storage.limits.budget / 8)
        guard requirement.size > 0, requirement.size <= limit else {
            trim()
            return nil
        }
        // A small reversal at a capacity boundary should not allocate again.
        // The ledger proves retirement. A slot can still retain the texture.
        if let old = spare.take() {
            if old.heap.size >= requirement.size, old.heap.size <= requirement.size * 3 / 2,
                old.heap.usedSize == 0, storage.reclaim(old.lease),
                let image = old.heap.makeTexture(descriptor: texture)
            {
                storage.read(old.lease)
                return (image, old.lease)
            }
            storage.release(old.lease)
        }
        // Four capacities per doubling. Growing a window can then reuse
        // memory without keeping a fullscreen allocation for a small window.
        let shift = max(0, Int.bitWidth - 1 - requirement.size.leadingZeroBitCount - 2)
        let quantum = max(1 << shift, requirement.align)
        let capacity = (requirement.size + quantum - 1) & ~(quantum - 1)
        // Slack must never evict useful contents or force a shortage. If
        // there's no room, the store tries its ordinary required image.
        guard capacity <= limit,
            let lease = storage.keep(.composition, bytes: UInt64(capacity), evict: { _ in })
        else { return nil }
        let description = MTLHeapDescriptor()
        description.storageMode = .private
        description.size = capacity
        guard let heap = device.makeHeap(descriptor: description), heap.size == capacity,
            let image = heap.makeTexture(descriptor: texture)
        else {
            storage.release(lease)
            return nil
        }
        storage.read(lease)
        return (image, lease)
    }

    func recycle(_ image: Image, lease: ImageStorage.Lease, after replacement: Image) -> Bool {
        guard spare == nil, let heap = image.heap, let next = replacement.heap,
            heap.size <= next.size * 3 / 2,
            storage.setAside(lease, evict: { [weak self] _ in self?.spare = nil })
        else { return false }
        spare = (heap, lease)
        returned = true
        return true
    }

    /// A frame at a stable size needs no second allocation.
    func settle(keeping: Bool) {
        if !keeping || !returned { trim() }
        returned = false
    }

    func trim() {
        if let spare = spare.take() { storage.release(spare.lease) }
    }

    deinit { trim() }
}
