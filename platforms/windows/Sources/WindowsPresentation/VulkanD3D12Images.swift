// Direct3D 12 textures applications drew, as a window on Vulkan shows them.
#if os(Windows)
package import RendererD3D12
package import RendererVulkan
import SkiaGraphiteBridge
import Vulkan
import VulkanC
import WinSDK

/// Imports applications' textures and fences into one Vulkan device. Vulkan
/// waits for a fence as a timeline semaphore, while Graphite waits for binary
/// ones, so a submission of its own turns each wait into the other.
@safe package final class VulkanD3D12Images {
    /// An application's fence, which the loan keeps alive, so no other fence
    /// takes its address.
    @safe private struct ImportedFence {
        let loan: D3D12ClientImage
        let fence: UnsafeMutableRawPointer
        let semaphore: VulkanTimeline

        init(_ loan: D3D12ClientImage, _ semaphore: VulkanTimeline) {
            self.loan = loan
            unsafe fence = loan.ready.fence
            self.semaphore = semaphore
        }
    }

    private var fences: [ImportedFence] = []
    /// As many views as commonly show at once. A forgotten fence is imported
    /// again.
    private static let fenceLimit = 8

    package init() {}

    package func client(_ image: D3D12ClientImage) -> VulkanClientImage {
        unsafe VulkanClientImage(
            width: image.width, height: image.height, format: VK_FORMAT_B8G8R8A8_UNORM,
            identity: UInt(bitPattern: image.resource),
            makeImage: { device in
                unsafe image.withTextureHandle {
                    unsafe device.importD3D12Texture($0, width: image.width, height: image.height)
                }
            },
            makeAcquire: { [self] in acquire(image, on: $0) },
            giveBack: { image.giveBack() })
    }

    private func acquire(_ image: D3D12ClientImage, on device: VulkanDeviceLifetime)
        -> VulkanLentAcquire?
    {
        let ready = unsafe image.ready
        let timeline: VulkanTimeline
        if let index = fences.firstIndex(where: { unsafe $0.fence == ready.fence }),
            fences[index].semaphore.device === device
        {
            let known = fences.remove(at: index)
            fences.append(known)
            timeline = known.semaphore
        } else {
            guard
                let imported = unsafe image.withReadyHandle({
                    unsafe device.importD3D12Fence($0)
                })
            else { return nil }
            timeline = imported
            fences.append(ImportedFence(image, imported))
            fences.removeFirst(max(0, fences.count - Self.fenceLimit))
        }
        return unsafe device.signalAfter(timeline, reaches: ready.value)
    }
}
#endif
