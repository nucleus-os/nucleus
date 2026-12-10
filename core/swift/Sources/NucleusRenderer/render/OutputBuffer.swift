// The mailbox render-target ring the renderer rotates through, and the
// scanout-copy generation pair.

/// A fixed-capacity ring of render targets the renderer rotates through for
/// mailbox presentation. Generic over the per-slot target so it composes over
/// the Vulkan image / output-buffer owner without coupling here.
package struct MailboxRing {
    package let capacity: Int
    private var nextSlot: Int = 0

    package init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    /// Advance to the next render slot (round-robin). Returns the slot index the
    /// caller should render into this frame.
    package mutating func acquireSlot() -> Int {
        let slot = nextSlot
        nextSlot = (nextSlot + 1) % capacity
        return slot
    }
}

/// A scanout-copy is the recorded blit of the composited target into the
/// presentation buffer when direct scanout is not eligible. Modeled here as the
/// source/target generation pair the renderer's frame queue resolves; the
/// recorded Vulkan copy binds in the renderer at the cutover.
package struct ScanoutCopy: Equatable, Sendable {
    package var sourceGeneration: UInt64
    package var targetGeneration: UInt64
    package init(sourceGeneration: UInt64, targetGeneration: UInt64) {
        self.sourceGeneration = sourceGeneration
        self.targetGeneration = targetGeneration
    }
}
