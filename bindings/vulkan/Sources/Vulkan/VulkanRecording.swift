#if os(Linux) || os(Android) || os(Windows)
package import VulkanC

/// A command buffer while its slot records it. Its commands are the generated
/// `vkCmd` calls. The view cannot outlive the scope it records in, so no
/// command reaches a buffer that ended, or one another recording reuses.
@safe package struct VulkanRecording: ~Copyable, ~Escapable {
    package let commands: VK.EncodingCommands
    /// The buffer, for a command without a generated call.
    package let commandBuffer: VK.CommandBuffer

    @_lifetime(borrow commandBuffer)
    init(_ commandBuffer: borrowing VK.CommandBuffer, _ commands: VK.EncodingCommands) {
        self.commandBuffer = copy commandBuffer
        self.commands = commands
    }
}

extension VulkanCommandSlot {
    /// Records commands for one submission, replacing what the slot held.
    /// The slot's previous submission must have completed.
    ///
    /// Returning from `body` ends the recording; submit the buffer only when
    /// the result is `VK_SUCCESS`. Throwing abandons it, and the buffer holds
    /// nothing to submit. Neither submits or waits.
    package func record(
        with commands: VK.EncodingCommands,
        _ body: (borrowing VulkanRecording) throws -> Void
    ) rethrows -> VkResult {
        let begun = unsafe commands.beginCommandBuffer(command, flags: .oneTimeSubmitBit)
        guard begun == VK_SUCCESS else { return begun }
        do {
            try body(VulkanRecording(command, commands))
        } catch {
            // Only a buffer that ended can begin again.
            _ = unsafe commands.endCommandBuffer(command)
            throw error
        }
        return unsafe commands.endCommandBuffer(command)
    }
}
#endif
