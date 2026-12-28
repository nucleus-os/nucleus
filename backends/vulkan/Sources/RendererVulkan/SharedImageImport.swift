// Images and timelines an application's own Vulkan device shares, as a window
// on Vulkan takes them.
#if os(Windows)
import NucleusDiagnostics
package import Vulkan
import VulkanC

private func reportImport(_ failure: String) {
    NucleusLogger(subsystem: "shared-image").error(failure)
}

/// A timeline an application's device signals, as this device imported it.
@safe private final class ImportedTimeline {
    private let owned: VkOwned<VK.Semaphore>
    var device: VulkanDeviceLifetime { owned.device }
    var semaphore: VK.Semaphore { owned.handle }

    init(consuming semaphore: consuming VkOwned<VK.Semaphore>) { owned = semaphore }
}

/// Applications' timelines, as one window's device imported them. A timeline
/// is waited for at a value, while Graphite waits for binary semaphores, so a
/// submission of its own turns each wait into the other.
///
/// The render thread owns it, and with it the queue.
@safe package final class LentTimelines {
    /// An application's timeline. Its owner keeps the handle open, so no other
    /// timeline takes the handle's value.
    @safe private struct Imported {
        let handle: UnsafeMutableRawPointer
        let owner: any AnyObject & Sendable
        let timeline: ImportedTimeline
    }

    private var imported: [Imported] = []
    /// As many views as commonly show at once. A forgotten timeline is
    /// imported again.
    private static let limit = 8

    package init() {}

    /// What the first submission to sample a frame waits for: `handle`'s
    /// timeline at `value`.
    package func acquire(
        _ handle: UnsafeMutableRawPointer, keptBy owner: any AnyObject & Sendable,
        reaching value: UInt64, on device: VulkanDeviceLifetime
    ) -> VulkanLentAcquire? {
        let timeline: ImportedTimeline
        if let index = imported.firstIndex(where: { unsafe $0.handle == handle }),
            imported[index].timeline.device === device
        {
            let known = imported.remove(at: index)
            imported.append(known)
            timeline = known.timeline
        } else {
            guard let semaphore = unsafe device.importTimeline(handle, report: reportImport) else {
                return nil
            }
            timeline = ImportedTimeline(consuming: semaphore)
            imported.append(unsafe Imported(handle: handle, owner: owner, timeline: timeline))
            imported.removeFirst(max(0, imported.count - Self.limit))
        }
        return device.signalAfter(timeline, reaches: value)
    }
}

extension VulkanDeviceLifetime {
    /// Queue the signal of a new binary semaphore for when `timeline` reaches
    /// `value`.
    fileprivate func signalAfter(_ timeline: ImportedTimeline, reaches value: UInt64)
        -> VulkanLentAcquire?
    {
        guard let submit = unsafe dispatch.vkQueueSubmit2, let signal = createSemaphore() else {
            return nil
        }
        var wait = unsafe VkSemaphoreSubmitInfo()
        unsafe wait.sType = VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO
        unsafe wait.semaphore = timeline.semaphore.raw
        unsafe wait.value = value
        unsafe wait.stageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
        var done = unsafe VkSemaphoreSubmitInfo()
        unsafe done.sType = VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO
        unsafe done.semaphore = signal.handle.raw
        unsafe done.stageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
        let result = withUnsafePointer(to: &wait) { wait in
            withUnsafePointer(to: &done) { done in
                var info = unsafe VkSubmitInfo2()
                unsafe info.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO_2
                unsafe info.waitSemaphoreInfoCount = 1
                unsafe info.pWaitSemaphoreInfos = wait
                unsafe info.signalSemaphoreInfoCount = 1
                unsafe info.pSignalSemaphoreInfos = done
                return unsafe submit(graphicsQueue.raw, 1, &info, nil)
            }
        }
        guard result == VK_SUCCESS else {
            reportImport("vkQueueSubmit2 failed: \(result.rawValue)")
            if result == VK_ERROR_DEVICE_LOST { markLost() }
            return nil
        }
        return VulkanLentAcquire(consuming: signal)
    }
}

extension VulkanClientImage {
    /// The image whose memory `memory` names, once `timeline` reaches `drawn`.
    /// `owner` keeps both handles open.
    package init(
        width: Int, height: Int, memory: UnsafeMutableRawPointer,
        timeline: UnsafeMutableRawPointer, drawn: UInt64, owner: any AnyObject & Sendable,
        timelines: LentTimelines, giveBack: @escaping () -> Void
    ) {
        unsafe self.init(
            width: width, height: height, format: VK_FORMAT_B8G8R8A8_UNORM,
            identity: UInt(bitPattern: memory),
            makeImage: { device in
                unsafe device.importSharedImage(
                    memory, keptBy: owner, width: width, height: height, report: reportImport)
            },
            makeAcquire: { device in
                unsafe timelines.acquire(timeline, keptBy: owner, reaching: drawn, on: device)
            },
            giveBack: giveBack)
    }
}
#endif
