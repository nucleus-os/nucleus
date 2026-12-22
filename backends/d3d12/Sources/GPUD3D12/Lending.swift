#if os(Windows)
package import GPUCore
internal import WinSDK
internal import WinSDK.DirectX.Direct3D12
internal import WindowsCOM
internal import WindowsGraphics

/// One frame of a shared texture, on loan to another queue of the same
/// `ID3D12Device`. The borrower samples the texture once ``ready`` is
/// reached and calls ``giveBack()`` when no work of its own will again.
///
/// Its references are immutable and Direct3D 12's objects are thread-safe,
/// so the loan may be returned on another thread than it was made on.
@safe package final class D3D12LentImage: @unchecked Sendable {
    package let width: Int
    package let height: Int
    private let texture: D3D12.Resource
    private let drawn: D3D12.Fence
    private let drawnValue: UInt64
    private let returned: D3D12.Fence
    private let returnValue: UInt64

    /// Takes references of its own to the `ID3D12Resource` and both fences.
    package init(
        width: Int, height: Int, texture: UnsafeMutableRawPointer, ready: D3D12FencePoint,
        returned: D3D12FencePoint
    ) {
        self.width = width
        self.height = height
        self.texture = unsafe D3D12.Resource(retaining: texture)
        drawn = unsafe D3D12.Fence(retaining: ready.fence)
        drawnValue = unsafe ready.value
        self.returned = unsafe D3D12.Fence(retaining: returned.fence)
        returnValue = unsafe returned.value
    }

    /// The `ID3D12Resource`, borrowed while the loan lives.
    package var resource: UnsafeMutableRawPointer { unsafe texture.raw }

    /// When the lender's drawing completes. The fence is borrowed while the
    /// loan lives.
    package var ready: D3D12FencePoint {
        unsafe D3D12FencePoint(fence: drawn.raw, value: drawnValue)
    }

    /// Call `body` with an NT handle to the texture, for another API to
    /// import, or to the fence ``ready`` names. Nil when none was made.
    package func withTextureHandle<R>(_ body: (UnsafeMutableRawPointer) -> R?) -> R? {
        unsafe withSharedHandle(to: D3D12.DeviceChild(retaining: texture.raw), body)
    }

    package func withReadyHandle<R>(_ body: (UnsafeMutableRawPointer) -> R?) -> R? {
        unsafe withSharedHandle(to: D3D12.DeviceChild(retaining: drawn.raw), body)
    }

    private func withSharedHandle<R>(
        to object: borrowing D3D12.DeviceChild, _ body: (UnsafeMutableRawPointer) -> R?
    ) -> R? {
        var handle: HANDLE?
        guard let device = try? texture.getDevice() as D3D12.Device,
            (try? unsafe device.createSharedHandle(
                object: object, attributes: nil, access: DWORD(GENERIC_ALL), name: nil,
                handle: &handle)) != nil,
            let handle = unsafe handle
        else { return nil }
        defer { unsafe CloseHandle(handle) }
        return unsafe body(handle)
    }

    /// Return the texture to its lender. A removed device's fences already
    /// read as returned.
    package func giveBack() { _ = try? returned.signal(value: returnValue) }
}

/// Lends one shared texture, a frame at a time.
@safe package final class D3D12Lender {
    private let texture: D3D12.Resource
    private let returned: D3D12.Fence
    private var value: UInt64 = 0

    /// `texture` comes from `device`'s `makeSharedTexture`.
    package init(_ texture: borrowing GPUTexture, on device: borrowing D3D12Device)
        throws(GPUError)
    {
        guard let resource = unsafe device.sharedResource(texture.handle) else {
            throw .invalidResource
        }
        do {
            returned = try device.context.device.createFence(
                initialValue: 0, flags: D3D12_FENCE_FLAG_NONE)
        } catch {
            throw .deviceUnavailable("Loan fence: \(error)")
        }
        self.texture = unsafe D3D12.Resource(retaining: resource)
    }

    /// Whether the borrower has returned every loan.
    package var isReturned: Bool { returned.getCompletedValue() >= value }

    /// The `ID3D12Resource`, borrowed while the lender lives.
    package var resource: UnsafeMutableRawPointer { unsafe texture.raw }

    /// Begin a loan, once the last ``isReturned``, and answer the point the
    /// borrower signals to end it.
    package func lend() -> D3D12FencePoint {
        precondition(isReturned, "the texture is still on loan")
        value += 1
        return unsafe D3D12FencePoint(fence: returned.raw, value: value)
    }

    /// End a loan the borrower refused.
    package func takeBack() { _ = try? returned.signal(value: value) }
}
#endif
