#if os(Linux) || os(Android) || os(Windows)

/// Only the synchronous C call may consume the address. The view cannot
/// outlive the stack that holds the root and its extensions.
@safe package struct VulkanBorrow<Address>: ~Copyable, ~Escapable {
    private let address: Address

    @_lifetime(borrow address)
    @unsafe init(_ address: borrowing Address) {
        self.address = copy address
    }

    /// The driver must not retain this pointer or any reachable storage.
    @unsafe package var pointer: Address { address }
}

/// Vulkan counts elements, not bytes. Never truncate to the ABI width.
package func vulkanCount(_ count: Int, matching other: Int? = nil) -> UInt32? {
    guard other == nil || other == count else { return nil }
    return UInt32(exactly: count)
}

/// Empty lists always present a null pointer, even for an empty slice.
@unsafe package func withVulkanArray<T: BitwiseCopyable, R>(
    _ elements: Span<T>, _ body: (UInt32, UnsafePointer<T>?) throws -> R
) rethrows -> R? {
    guard let count = vulkanCount(elements.count) else { return nil }
    if count == 0 { return try body(0, nil) }
    return try elements.withUnsafeBufferPointer { buffer in
        try unsafe body(count, buffer.baseAddress)
    }
}
#endif
