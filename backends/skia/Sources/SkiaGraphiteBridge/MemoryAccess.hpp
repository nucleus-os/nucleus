// Keeps a context's threads from using a memory block while one maps it.
//
// Recorders on different threads take buffers from the blocks of one
// allocator. Vulkan has whoever maps or unmaps a block keep every other use
// of it off meanwhile, binding included. Skia binds a buffer to its block
// itself, outside any lock its allocator holds. Its Vulkan entry points come
// from this bridge, so the ones that use a block take a lock here.

#pragma once

#if !defined(__APPLE__)

#include <atomic>
#include <cstring>
#include <mutex>
#include <shared_mutex>

#include "include/private/gpu/vk/SkiaVulkan.h"

namespace bitmeadow::skia {

/// The entry points that use device memory from the CPU. Mapping and
/// unmapping are exclusive; the others may run beside one another.
class MemoryAccess {
public:
    /// The entry points Graphite is given in place of the driver's. Null for
    /// every other name, and for one the driver lacks.
    static PFN_vkVoidFunction replacement(const char *name) {
        return find<Map, Unmap, Flush, Invalidate, BindBuffer, BindImage, BindBuffers,
                    BindBuffersKHR, BindImages, BindImagesKHR>(name);
    }

    /// Find the driver's own. Every device of the process answers through the
    /// loader's functions, which `instance` gives for each entry point.
    static void resolveDriver(VkInstance instance) {
        resolve<Map, Unmap, Flush, Invalidate, BindBuffer, BindImage, BindBuffers,
                BindBuffersKHR, BindImages, BindImagesKHR>(instance);
    }

private:
    /// One entry point, called under `Lock`.
    template <typename Entry, typename Lock, typename Function>
    struct Guarded;

    template <typename Entry, typename Lock, typename Result, typename... Arguments>
    struct Guarded<Entry, Lock, Result(VKAPI_PTR *)(Arguments...)> {
        using Function = Result(VKAPI_PTR *)(Arguments...);
        static inline std::atomic<Function> driver{nullptr};

        static VKAPI_ATTR Result VKAPI_CALL call(Arguments... arguments) {
            const Lock held(blocks);
            return driver.load(std::memory_order_relaxed)(arguments...);
        }
    };

    using Exclusive = std::unique_lock<std::shared_mutex>;
    using Beside = std::shared_lock<std::shared_mutex>;

    struct Map : Guarded<Map, Exclusive, PFN_vkMapMemory> {
        static constexpr const char *name = "vkMapMemory";
    };
    struct Unmap : Guarded<Unmap, Exclusive, PFN_vkUnmapMemory> {
        static constexpr const char *name = "vkUnmapMemory";
    };
    struct Flush : Guarded<Flush, Beside, PFN_vkFlushMappedMemoryRanges> {
        static constexpr const char *name = "vkFlushMappedMemoryRanges";
    };
    struct Invalidate : Guarded<Invalidate, Beside, PFN_vkInvalidateMappedMemoryRanges> {
        static constexpr const char *name = "vkInvalidateMappedMemoryRanges";
    };
    struct BindBuffer : Guarded<BindBuffer, Beside, PFN_vkBindBufferMemory> {
        static constexpr const char *name = "vkBindBufferMemory";
    };
    struct BindImage : Guarded<BindImage, Beside, PFN_vkBindImageMemory> {
        static constexpr const char *name = "vkBindImageMemory";
    };
    struct BindBuffers : Guarded<BindBuffers, Beside, PFN_vkBindBufferMemory2> {
        static constexpr const char *name = "vkBindBufferMemory2";
    };
    struct BindBuffersKHR : Guarded<BindBuffersKHR, Beside, PFN_vkBindBufferMemory2> {
        static constexpr const char *name = "vkBindBufferMemory2KHR";
    };
    struct BindImages : Guarded<BindImages, Beside, PFN_vkBindImageMemory2> {
        static constexpr const char *name = "vkBindImageMemory2";
    };
    struct BindImagesKHR : Guarded<BindImagesKHR, Beside, PFN_vkBindImageMemory2> {
        static constexpr const char *name = "vkBindImageMemory2KHR";
    };

    template <typename... Entries>
    static PFN_vkVoidFunction find(const char *name) {
        PFN_vkVoidFunction found = nullptr;
        ((std::strcmp(name, Entries::name) == 0 && Entries::driver.load() != nullptr
              ? void(found = reinterpret_cast<PFN_vkVoidFunction>(&Entries::call))
              : void()),
         ...);
        return found;
    }

    template <typename... Entries>
    static void resolve(VkInstance instance) {
        (Entries::driver.store(reinterpret_cast<typename Entries::Function>(
             vkGetInstanceProcAddr(instance, Entries::name))),
         ...);
    }

    /// Calls are short and few, so the process's devices share one lock.
    static inline std::shared_mutex blocks;
};

}  // namespace bitmeadow::skia

#endif
