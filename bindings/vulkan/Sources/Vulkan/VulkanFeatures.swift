#if os(Linux) || os(Android) || os(Windows)
package import VulkanC

/// VulkanGen checks the common input and output roots and supplies the
/// registry tag. The C importer owns field layout and alignment.
package protocol VulkanFeatureNode {
    static var featureTag: VkStructureType { get }
    var sType: VkStructureType { get set }
    @unsafe mutating func linkFeature(_ next: UnsafeMutableRawPointer?)
}

/// A feature chain borrows stack storage for one synchronous driver call.
/// The head is the only root. Nested members are detached on every return,
/// leaving only the driver's value fields in the caller's variables.
@safe package struct VulkanFeatureChain: ~Escapable, ~Copyable {
    private let head: UnsafeMutablePointer<VkPhysicalDeviceFeatures2>
    private var tags: Set<UInt32> = []

    @_lifetime(borrow pointer)
    private init(_ pointer: borrowing UnsafeMutablePointer<VkPhysicalDeviceFeatures2>) {
        unsafe head = copy pointer
    }

    package static func withRoot<R>(_ body: (inout Self) throws -> R) rethrows -> R {
        var root = unsafe VkPhysicalDeviceFeatures2()
        unsafe root.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2
        return try withUnsafeMutablePointer(to: &root) { pointer in
            var chain = unsafe Self(pointer)
            return try body(&chain)
        }
    }

    /// Prepend a member. Reject duplicate structure types before touching the
    /// driver. A disabled optional member contributes no link.
    package mutating func withNode<Node: VulkanFeatureNode, R>(
        _ node: inout Node, enabled: Bool = true, _ body: (inout Self) throws -> R
    ) rethrows -> R {
        guard enabled else { return try body(&self) }
        let tag = Node.featureTag
        precondition(tags.insert(VK.bits(tag)).inserted, "duplicate Vulkan feature")
        node.sType = tag
        let previous = unsafe head.pointee.pNext
        unsafe node.linkFeature(previous)
        defer {
            unsafe node.linkFeature(nil)
            tags.remove(VK.bits(tag))
        }
        return try withUnsafeMutablePointer(to: &node) { pointer in
            unsafe head.pointee.pNext = UnsafeMutableRawPointer(pointer)
            defer { unsafe head.pointee.pNext = previous }
            return try body(&self)
        }
    }

    /// The C call may fill value fields but must preserve links and retain no pointer.
    @unsafe package func query<R>(_ call: (UnsafeMutablePointer<VkPhysicalDeviceFeatures2>) -> R)
        -> R
    {
        unsafe call(head)
    }

    /// Device creation reads the chain synchronously and retains no pointer.
    @unsafe package func enable<R>(_ call: (UnsafePointer<VkPhysicalDeviceFeatures2>) -> R) -> R {
        unsafe call(UnsafePointer(head))
    }
}
#endif
