// How long the GPU spent on each render pass of a submission.
//
// Graphite times a submission as a whole. Its Vulkan entry points come from
// this bridge, so the two that begin and end a render pass write a timestamp
// around it here, into the command buffer the pass is recorded in. That adds
// no submission and moves no pass, so the passes stay the ones an untimed
// frame has.

#pragma once

#if !defined(__APPLE__)

#include <array>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <memory>
#include <optional>
#include <vector>

#include "SkiaGraphite/Graphite.hpp"
#include "include/private/gpu/vk/SkiaVulkan.h"

namespace nucleus::skia {

/// The timestamps of one device's timed submissions. A submission claims a
/// slot, records into it on the thread that inserts it, and frees it when its
/// completion reads or drops it.
class PassTimer {
public:
    /// A submission past this many in flight goes untimed.
    static constexpr uint32_t submissions = 8;
    /// A submission with more passes reports none: a partial list would say
    /// the wrong pass came last.
    static constexpr uint32_t passes = 64;

    /// The entry points Graphite is given in place of the driver's. Null for
    /// every other name.
    static PFN_vkVoidFunction replacement(const char *name) {
        if (std::strcmp(name, "vkCmdBeginRenderPass") == 0 && driverBegin.load()) {
            return reinterpret_cast<PFN_vkVoidFunction>(&beginRenderPass);
        }
        if (std::strcmp(name, "vkCmdEndRenderPass") == 0 && driverEnd.load()) {
            return reinterpret_cast<PFN_vkVoidFunction>(&endRenderPass);
        }
        return nullptr;
    }

    /// Find what the replacements call. The instance's entry points dispatch
    /// on the command buffer, so one pair serves every device.
    static void resolveDriver(VkInstance instance) {
        driverBegin.store(reinterpret_cast<PFN_vkCmdBeginRenderPass>(
            vkGetInstanceProcAddr(instance, "vkCmdBeginRenderPass")));
        driverEnd.store(reinterpret_cast<PFN_vkCmdEndRenderPass>(
            vkGetInstanceProcAddr(instance, "vkCmdEndRenderPass")));
    }

    /// Null when the queue family has no timestamps.
    static std::shared_ptr<PassTimer> make(
        VkInstance instance, VkPhysicalDevice physicalDevice, VkDevice device,
        uint32_t queueFamily) {
        auto timer = std::shared_ptr<PassTimer>(new PassTimer(device));
        const auto families = reinterpret_cast<PFN_vkGetPhysicalDeviceQueueFamilyProperties>(
            vkGetInstanceProcAddr(instance, "vkGetPhysicalDeviceQueueFamilyProperties"));
        const auto properties = reinterpret_cast<PFN_vkGetPhysicalDeviceProperties>(
            vkGetInstanceProcAddr(instance, "vkGetPhysicalDeviceProperties"));
        const auto create = reinterpret_cast<PFN_vkCreateQueryPool>(
            vkGetDeviceProcAddr(device, "vkCreateQueryPool"));
        if (!families || !properties || !create || !timer->loaded()) return nullptr;

        uint32_t count = 0;
        families(physicalDevice, &count, nullptr);
        std::vector<VkQueueFamilyProperties> found(count);
        families(physicalDevice, &count, found.data());
        if (queueFamily >= count) return nullptr;
        const uint32_t bits = found[queueFamily].timestampValidBits;
        if (bits == 0) return nullptr;
        timer->mask_ = bits >= 64 ? ~uint64_t{0} : (uint64_t{1} << bits) - 1;

        VkPhysicalDeviceProperties limits;
        properties(physicalDevice, &limits);
        timer->period_ = limits.limits.timestampPeriod;

        VkQueryPoolCreateInfo info = {};
        info.sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO;
        info.queryType = VK_QUERY_TYPE_TIMESTAMP;
        info.queryCount = submissions * passes * 2;
        if (create(device, &info, nullptr, &timer->pool_) != VK_SUCCESS) return nullptr;
        return timer;
    }

    PassTimer(const PassTimer &) = delete;
    PassTimer &operator=(const PassTimer &) = delete;
    ~PassTimer() {
        if (pool_ != VK_NULL_HANDLE) destroy_(device_, pool_, nullptr);
    }

    /// A slot for a submission about to be inserted, until `take` or `drop`.
    std::optional<uint32_t> claim() {
        for (uint32_t slot = 0; slot < submissions; ++slot) {
            if (!slots_[slot].claimed.exchange(true, std::memory_order_acquire)) {
                slots_[slot].begun = 0;
                return slot;
            }
        }
        return std::nullopt;
    }

    void drop(uint32_t slot) { slots_[slot].claimed.store(false, std::memory_order_release); }

    /// The passes of a submission the GPU finished, in the order it drew them.
    std::vector<RenderPassTime> take(uint32_t slot) {
        std::vector<RenderPassTime> result;
        const Slot &recorded = slots_[slot];
        if (recorded.begun > 0 && recorded.begun <= passes) {
            std::array<uint64_t, passes * 2> stamps;
            if (results_(device_, pool_, first(slot), recorded.begun * 2, sizeof(stamps),
                         stamps.data(), sizeof(uint64_t),
                         VK_QUERY_RESULT_64_BIT) == VK_SUCCESS) {
                result.reserve(recorded.begun);
                for (uint32_t pass = 0; pass < recorded.begun; ++pass) {
                    const uint64_t ticks = (stamps[pass * 2 + 1] - stamps[pass * 2]) & mask_;
                    result.push_back({
                        recorded.areas[pass].width, recorded.areas[pass].height,
                        static_cast<uint64_t>(static_cast<double>(ticks) * period_)});
                }
            }
        }
        drop(slot);
        return result;
    }

    /// Times the passes this thread records while it lives.
    class Recording {
    public:
        Recording(PassTimer *timer, uint32_t slot) {
            recordingTimer = timer;
            recordingSlot = slot;
        }
        ~Recording() { recordingTimer = nullptr; }
        Recording(const Recording &) = delete;
        Recording &operator=(const Recording &) = delete;
    };

private:
    struct Slot {
        std::atomic<bool> claimed{false};
        uint32_t begun = 0;
        std::array<VkExtent2D, passes> areas{};
    };

    explicit PassTimer(VkDevice device) : device_(device) {
        destroy_ = load<PFN_vkDestroyQueryPool>("vkDestroyQueryPool");
        reset_ = load<PFN_vkCmdResetQueryPool>("vkCmdResetQueryPool");
        write_ = load<PFN_vkCmdWriteTimestamp>("vkCmdWriteTimestamp");
        results_ = load<PFN_vkGetQueryPoolResults>("vkGetQueryPoolResults");
    }

    template <typename Function> Function load(const char *name) {
        return reinterpret_cast<Function>(vkGetDeviceProcAddr(device_, name));
    }

    bool loaded() const { return destroy_ && reset_ && write_ && results_; }

    static uint32_t first(uint32_t slot) { return slot * passes * 2; }

    // Both stamps wait for the work before them to leave the pipeline. A pass
    // then starts where the one before it ended, and none is counted twice.
    void begin(VkCommandBuffer commands, uint32_t slot, VkExtent2D area) {
        Slot &recorded = slots_[slot];
        const uint32_t pass = recorded.begun++;
        if (pass >= passes) return;
        recorded.areas[pass] = area;
        reset_(commands, pool_, first(slot) + pass * 2, 2);
        write_(commands, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, pool_, first(slot) + pass * 2);
    }

    void end(VkCommandBuffer commands, uint32_t slot) {
        const uint32_t begun = slots_[slot].begun;
        if (begun == 0 || begun > passes) return;
        write_(commands, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, pool_,
               first(slot) + (begun - 1) * 2 + 1);
    }

    static VKAPI_ATTR void VKAPI_CALL beginRenderPass(
        VkCommandBuffer commands, const VkRenderPassBeginInfo *info, VkSubpassContents contents) {
        // A query pool resets only outside a render pass.
        if (recordingTimer) {
            recordingTimer->begin(commands, recordingSlot, info->renderArea.extent);
        }
        driverBegin.load(std::memory_order_relaxed)(commands, info, contents);
    }

    static VKAPI_ATTR void VKAPI_CALL endRenderPass(VkCommandBuffer commands) {
        driverEnd.load(std::memory_order_relaxed)(commands);
        if (recordingTimer) recordingTimer->end(commands, recordingSlot);
    }

    static inline std::atomic<PFN_vkCmdBeginRenderPass> driverBegin{nullptr};
    static inline std::atomic<PFN_vkCmdEndRenderPass> driverEnd{nullptr};
    static inline thread_local PassTimer *recordingTimer = nullptr;
    static inline thread_local uint32_t recordingSlot = 0;

    VkDevice device_;
    VkQueryPool pool_ = VK_NULL_HANDLE;
    uint64_t mask_ = 0;
    double period_ = 1;
    PFN_vkDestroyQueryPool destroy_ = nullptr;
    PFN_vkCmdResetQueryPool reset_ = nullptr;
    PFN_vkCmdWriteTimestamp write_ = nullptr;
    PFN_vkGetQueryPoolResults results_ = nullptr;
    std::array<Slot, submissions> slots_;
};

}  // namespace nucleus::skia

#endif
