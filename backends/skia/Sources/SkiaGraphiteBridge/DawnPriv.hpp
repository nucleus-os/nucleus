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
#include <vector>

#include "PipelineStorage.hpp"
#include "SkiaGraphite/Graphite.hpp"
#include "dawn/native/DawnNative.h"
#include "webgpu/webgpu_cpp.h"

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

struct DawnDevice::Impl {
    // Declared first, so they outlive the device, whose callbacks write
    // them until it is destroyed.
    std::atomic<bool> lost{false};
    std::mutex errorsLock;
    std::vector<std::string> errors;
    DawnPipelineCache pipelines;
    std::unique_ptr<dawn::native::Instance> instance;
    wgpu::Device device;
};

}  // namespace nucleus::skia

#endif
