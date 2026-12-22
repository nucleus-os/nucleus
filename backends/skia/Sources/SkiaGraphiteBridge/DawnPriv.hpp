// Dawn's device state, which the Graphite context made on it shares.

#pragma once

#if defined(_WIN32)

#include <atomic>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "SkiaGraphite/Graphite.hpp"
#include "dawn/native/DawnNative.h"
#include "webgpu/webgpu_cpp.h"

namespace nucleus::skia {

struct DawnDevice::Impl {
    // Declared first, so they outlive the device, whose callbacks write
    // them until it is destroyed.
    std::atomic<bool> lost{false};
    std::mutex errorsLock;
    std::vector<std::string> errors;
    std::unique_ptr<dawn::native::Instance> instance;
    wgpu::Device device;
};

}  // namespace nucleus::skia

#endif
