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
#include <cinttypes>
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <vector>

#include "SkiaGraphite/Graphite.hpp"
#include "include/private/gpu/vk/SkiaVulkan.h"

namespace bitmeadow::skia {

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
        if (driverCreate.load() && driverDestroy.load()) {
            if (std::strcmp(name, "vkCreateFramebuffer") == 0) {
                return reinterpret_cast<PFN_vkVoidFunction>(&createFramebuffer);
            }
            if (std::strcmp(name, "vkDestroyFramebuffer") == 0) {
                return reinterpret_cast<PFN_vkVoidFunction>(&destroyFramebuffer);
            }
        }
        if (std::strcmp(name, "vkCmdBeginRenderPass") == 0 && driverBegin.load()) {
            return reinterpret_cast<PFN_vkVoidFunction>(&beginRenderPass);
        }
        if (std::strcmp(name, "vkCmdEndRenderPass") == 0 && driverEnd.load()) {
            return reinterpret_cast<PFN_vkVoidFunction>(&endRenderPass);
        }
        return nullptr;
    }

    /// The loader dispatches on the device or command buffer passed to
    /// each entry point.
    static void resolveDriver(VkInstance instance) {
        driverCreate.store(reinterpret_cast<PFN_vkCreateFramebuffer>(
            vkGetInstanceProcAddr(instance, "vkCreateFramebuffer")));
        driverDestroy.store(reinterpret_cast<PFN_vkDestroyFramebuffer>(
            vkGetInstanceProcAddr(instance, "vkDestroyFramebuffer")));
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
                    auto report = recorded.reports[pass];
                    report.elapsedNs = static_cast<uint64_t>(static_cast<double>(ticks) * period_);
                    result.push_back(report);
                }
            }
        }
        drop(slot);
        return result;
    }

    struct Binding {
        VkImageView view = VK_NULL_HANDLE;
        FrameAttachment role = FrameAttachment::unknown;
        uint64_t resource = 0;
    };
    /// One for each named role, in their order.
    using Bindings = std::array<Binding, namedFrameAttachments>;

    /// Owned by one Graphite context. Submissions without a completion
    /// token still have distinct recordings in a capture.
    struct Context {
        explicit Context(uint64_t id) : id(id) {}

        const uint64_t id;
        uint64_t recording = 0;
        PFN_vkCmdBeginDebugUtilsLabelEXT begin = nullptr;
        PFN_vkCmdEndDebugUtilsLabelEXT end = nullptr;

        bool label(VkInstance instance) {
            if (!instance) return false;
            auto start = reinterpret_cast<PFN_vkCmdBeginDebugUtilsLabelEXT>(
                vkGetInstanceProcAddr(instance, "vkCmdBeginDebugUtilsLabelEXT"));
            auto stop = reinterpret_cast<PFN_vkCmdEndDebugUtilsLabelEXT>(
                vkGetInstanceProcAddr(instance, "vkCmdEndDebugUtilsLabelEXT"));
            if (!start || !stop) return false;
            begin = start;
            end = stop;
            return true;
        }
    };

    /// Identify actual passes at insertion. Graphite can merge several
    /// planned draws or split one into many passes.
    class Recording {
    public:
        Recording(Context &context, uint64_t serial, PassTimer *timer, uint32_t slot,
                  VkDevice device, const Bindings *bindings)
            : context_(context), timer_(timer), slot_(slot), previous_(current),
              device_(device), bindings_(bindings),
              report_{context.id, ++context.recording, serial} {
            current = this;
        }
        ~Recording() { current = previous_; }
        Recording(const Recording &) = delete;
        Recording &operator=(const Recording &) = delete;

        void begin(VkCommandBuffer commands, const VkRenderPassBeginInfo &info) {
            const auto area = info.renderArea.extent;
            const auto binding = bindings_ ? lookup(device_, info.framebuffer, *bindings_) : Binding{};
            ++report_.pass;
            report_.attachment = binding.role;
            report_.resource = binding.resource;
            report_.width = area.width;
            report_.height = area.height;
            if (context_.begin) {
                char name[224];
                std::snprintf(name, sizeof(name),
                    "Bitmeadow context=%" PRIu64 " recording=%" PRIu64 " serial=%" PRIu64
                    " pass=%u %ux%u attachment=%s resource=%" PRIu64,
                    report_.context, report_.recording, report_.serial,
                    report_.pass, area.width, area.height, roleName(binding.role), binding.resource);
                VkDebugUtilsLabelEXT label{};
                label.sType = VK_STRUCTURE_TYPE_DEBUG_UTILS_LABEL_EXT;
                label.pLabelName = name;
                context_.begin(commands, &label);
            }
            if (timer_) timer_->begin(commands, slot_, report_);
        }

        void end(VkCommandBuffer commands) {
            if (timer_) timer_->end(commands, slot_);
            if (context_.end) context_.end(commands);
        }

    private:
        Context &context_;
        PassTimer *timer_;
        uint32_t slot_;
        Recording *previous_;
        VkDevice device_;
        const Bindings *bindings_;
        RenderPassTime report_;
    };

private:
    static const char *roleName(FrameAttachment role) {
        switch (role) {
            case FrameAttachment::composition: return "composition";
            case FrameAttachment::target: return "target";
            case FrameAttachment::pointerBlend: return "pointer_blend";
            case FrameAttachment::retained: return "retained";
            case FrameAttachment::filtered: return "filtered";
            default: return "unknown";
        }
    }

    // Graphite caches framebuffers across recordings. Keep just their
    // immutable views, never a role, which belongs to one recording.
    // Destruction may run outside insertion. Forget the handles before
    // the driver can recycle them. No GPU resource is retained here.
    using Views = std::array<VkImageView, 3>;
    static inline std::mutex viewMutex;
    static inline std::map<std::pair<VkDevice, VkFramebuffer>, Views> views;
    static inline std::atomic<bool> hasViews{false};

    static Binding lookup(VkDevice device, VkFramebuffer framebuffer, const Bindings &bindings) {
        std::lock_guard guard(viewMutex);
        auto found = views.find({device, framebuffer});
        if (found == views.end()) return {};
        Binding result;
        for (const auto &entry : bindings) {
            if (!entry.view) continue;
            for (auto view : found->second) {
                if (view != entry.view) continue;
                if (result.view) return {}; // ambiguous
                result = entry;
            }
        }
        return result;
    }

    static VKAPI_ATTR VkResult VKAPI_CALL createFramebuffer(
        VkDevice device, const VkFramebufferCreateInfo *info,
        const VkAllocationCallbacks *allocator, VkFramebuffer *out) {
        const auto result = driverCreate.load(std::memory_order_relaxed)(device, info, allocator, out);
        if (result == VK_SUCCESS && current &&
            !(info->flags & VK_FRAMEBUFFER_CREATE_IMAGELESS_BIT) &&
            info->pAttachments && info->attachmentCount <= Views{}.size()) {
            Views attachments{};
            for (uint32_t i = 0; i < info->attachmentCount; ++i) {
                attachments[i] = info->pAttachments[i];
            }
            // Diagnostics must never turn a successful creation into a failure.
            interopVoid([&] {
                std::lock_guard guard(viewMutex);
                views.emplace(std::make_pair(device, *out), attachments);
                hasViews.store(true, std::memory_order_release);
            });
        }
        return result;
    }

    static VKAPI_ATTR void VKAPI_CALL destroyFramebuffer(
        VkDevice device, VkFramebuffer framebuffer, const VkAllocationCallbacks *allocator) {
        if (hasViews.load(std::memory_order_acquire)) {
            std::lock_guard guard(viewMutex);
            views.erase({device, framebuffer});
            hasViews.store(!views.empty(), std::memory_order_release);
        }
        driverDestroy.load(std::memory_order_relaxed)(device, framebuffer, allocator);
    }

    struct Slot {
        std::atomic<bool> claimed{false};
        uint32_t begun = 0;
        std::array<RenderPassTime, passes> reports{};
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
    void begin(VkCommandBuffer commands, uint32_t slot, const RenderPassTime &report) {
        Slot &recorded = slots_[slot];
        const uint32_t pass = recorded.begun++;
        if (pass >= passes) return;
        recorded.reports[pass] = report;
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
        if (current) current->begin(commands, *info);
        driverBegin.load(std::memory_order_relaxed)(commands, info, contents);
    }

    static VKAPI_ATTR void VKAPI_CALL endRenderPass(VkCommandBuffer commands) {
        driverEnd.load(std::memory_order_relaxed)(commands);
        if (current) current->end(commands);
    }

    static inline std::atomic<PFN_vkCreateFramebuffer> driverCreate{nullptr};
    static inline std::atomic<PFN_vkDestroyFramebuffer> driverDestroy{nullptr};
    static inline std::atomic<PFN_vkCmdBeginRenderPass> driverBegin{nullptr};
    static inline std::atomic<PFN_vkCmdEndRenderPass> driverEnd{nullptr};
    static inline thread_local Recording *current = nullptr;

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

}  // namespace bitmeadow::skia

#endif
