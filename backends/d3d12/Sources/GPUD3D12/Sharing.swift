#if os(Windows)
package import GPUCore
internal import WinSDK
internal import WinSDK.DirectX.Direct3D12
internal import WindowsCOM
internal import WindowsGraphics

/// A value of an `ID3D12Fence`, which work on one queue signals and work on
/// another waits for. The fence is borrowed from whoever reports the point.
@unsafe package struct D3D12FencePoint {
    package var fence: UnsafeMutableRawPointer
    package var value: UInt64

    package init(fence: UnsafeMutableRawPointer, value: UInt64) {
        unsafe self.fence = fence
        unsafe self.value = value
    }
}

/// Textures this device and another queue of the same `ID3D12Device` take
/// turns drawing to. This device's turn ends with a frame, whose
/// ``submittedWork`` the other waits for; the other's turn ends with the
/// points ``wait(for:)`` takes. Nothing here draws to or reads a shared
/// texture during the other's turn.
extension D3D12Device {
    /// Allocate a BGRA8 color target another queue also draws to. It holds
    /// sRGB-encoded bytes, which this device writes and reads as sRGB.
    package mutating func makeSharedTexture(_ d: TextureDescriptor) throws(GPUError) -> GPUTexture {
        guard d.depth == 1, d.width <= 16384, d.height <= 16384 else { throw .invalidResource }
        let h: TextureHandle = register()
        targets[h] = try Target(context, d, shared: true)
        return adopt(h, d)
    }

    /// The `ID3D12Resource` of a shared texture, borrowed while the texture
    /// lives. Nil for a texture that is not shared, belongs to another
    /// device or was released.
    package func sharedResource(_ texture: TextureHandle) -> UnsafeMutableRawPointer? {
        guard let target = targets[texture], target.shared else { return nil }
        return unsafe target.resource.raw
    }

    /// When the frames submitted so far have completed. The fence is
    /// borrowed while the device lives.
    package var submittedWork: D3D12FencePoint {
        unsafe D3D12FencePoint(
            fence: queue.fence.raw, value: queue.recording ? queue.serial - 1 : queue.serial)
    }

    /// Whether `beginFrame()` would find a free slot, so it returns at once.
    /// Always true on a removed device, whose frames complete at once.
    package var canBeginFrameWithoutWaiting: Bool { queue.hasFreeSlot }

    /// The frame submitted last, for ``hasCompleted(frame:)``.
    package var submittedFrame: UInt64 { queue.recording ? queue.serial - 1 : queue.serial }

    /// Whether the GPU has finished frame `frame` and all before it.
    package func hasCompleted(frame: UInt64) -> Bool { queue.completed >= frame }

    /// Throws once Direct3D 12 has removed the device.
    package func checkHealth() throws(GPUError) {
        if let removal { throw removal }
    }

    /// Whether the GPU has finished every submitted frame.
    package var isIdle: Bool {
        queue.completed >= (queue.recording ? queue.serial - 1 : queue.serial)
    }

    /// Hold every later frame on the GPU until `point`. The CPU does not
    /// wait. The fence must belong to this device's `ID3D12Device`, and
    /// something must already be due to signal the value.
    package mutating func wait(for point: D3D12FencePoint) throws(GPUError) {
        let fence = unsafe D3D12.Fence(retaining: point.fence)
        do {
            let owner: D3D12.Device = try fence.getDevice()
            guard unsafe owner.raw == context.device.raw else { throw GPUError.invalidResource }
        } catch let error as GPUError {
            throw error
        } catch {
            throw .deviceUnavailable("Shared fence: \(error)")
        }
        unsafe queue.wait(for: fence, value: point.value)
    }
}
#endif
