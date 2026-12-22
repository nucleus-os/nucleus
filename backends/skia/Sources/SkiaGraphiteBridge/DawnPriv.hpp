// Dawn's device state, which the Graphite context made on it shares.

#pragma once

#if defined(_WIN32)

#include <atomic>
#include <cstddef>
#include <memory>
#include <mutex>
#include <span>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

#include "PipelineStorage.hpp"
#include "SkiaGraphite/Graphite.hpp"
#include "dawn/native/D3D12Backend.h"
#include "dawn/native/DawnNative.h"
#include "webgpu/webgpu_cpp.h"
// The COM headers define this word, which Skia's Vulkan code names things.
#undef interface

namespace nucleus::skia {

/// The shaders and pipelines Dawn compiled, each under the key Dawn gives
/// it, in memory and in one file. The key names Dawn's version, the adapter
/// and its driver, and Dawn checks each entry's hash, so an entry another
/// driver wrote is never asked for and a damaged one is compiled again.
/// Dawn calls from any thread.
class DawnPipelineCache {
public:
    /// Load the file at `path`, and store to it. An empty path keeps
    /// nothing across devices. Called once, before the device is made.
    void open(std::string path);
    /// Copy the entry under `key` into `value` and return its size, or only
    /// return its size when `value` is empty. 0 when there is none.
    size_t load(std::span<const std::byte> key, std::span<std::byte> value);
    void store(std::span<const std::byte> key, std::span<const std::byte> value);
    /// Write the file when an entry was added since the last write.
    void sync();
    uint64_t loadedBytes() const;
    DawnPipelineCacheUse use() const;

private:
    struct Entry {
        std::string value;
        bool used = false;
    };
    mutable std::mutex lock_;
    std::unordered_map<std::string, Entry> entries_;
    std::unique_ptr<FilePipelineStorage> file_;
    DawnPipelineCacheUse use_;
    bool changed_ = false;
};

/// The fences that crossed between Dawn's queue and other queues of its
/// `ID3D12Device`, each as Dawn and as Direct3D 12 name it. Crossing opens a
/// kernel handle, so the fences in use stay here.
class DawnFences {
public:
    /// Dawn's name for a fence of `device`'s `ID3D12Device`; null for any
    /// other fence.
    wgpu::SharedFence import(const wgpu::Device &device, ID3D12Fence *fence);
    /// Direct3D 12's name for a fence Dawn reports, null when it has none.
    ID3D12Fence *native(const wgpu::Device &device, const wgpu::SharedFence &fence);

private:
    using Native = Microsoft::WRL::ComPtr<ID3D12Fence>;
    void add(Native native, wgpu::SharedFence shared);
    std::vector<std::pair<Native, wgpu::SharedFence>> fences_;
};

struct DawnDevice::Impl {
    // Declared first, so they outlive the device, whose callbacks write
    // them until it is destroyed.
    std::atomic<bool> lost{false};
    std::mutex errorsLock;
    std::vector<std::string> errors;
    DawnPipelineCache pipelines;
    std::unique_ptr<dawn::native::Instance> instance;
    wgpu::Device device;
    // Whether the adapter shares textures and fences by Direct3D 12.
    bool shares = false;
    DawnFences fences;
    // The queue's timestamp frequency, once a submission was timed.
    uint64_t ticksPerSecond = 0;

    // A duration the queue timed; 0 when its frequency cannot be read.
    uint64_t nanoseconds(uint64_t ticks);
};

struct DawnSharedTexture::Impl {
    // Declared first, so the device outlives the texture.
    std::shared_ptr<DawnDevice::Impl> device;
    wgpu::SharedTextureMemory memory;
    wgpu::Texture texture;
    bool open = false;
    bool retired = false;

    DawnAccessEnd end();
    ~Impl() {
        if (open) end();
    }
};

}  // namespace nucleus::skia

#endif
