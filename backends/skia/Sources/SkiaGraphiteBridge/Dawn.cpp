// A Dawn device on a D3D12 adapter, which Graphite draws through on Windows.

#if defined(_WIN32)

#include "DawnPriv.hpp"
#include "DrawingPriv.hpp"

#include <cstring>
#include <iterator>
#include <utility>

#include "dawn/native/D3D12Backend.h"

namespace nucleus::skia {

namespace {

// Graphite's Dawn backend uses each of these the adapter offers, and works
// without any of them.
constexpr wgpu::FeatureName preferredFeatures[] = {
    wgpu::FeatureName::BufferMapExtendedUsages,
    wgpu::FeatureName::DawnAllowUndefinedLoadStoreOp,
    wgpu::FeatureName::DawnLoadResolveTexture,
    wgpu::FeatureName::DawnPartialLoadResolveTexture,
    wgpu::FeatureName::DawnTexelCopyBufferRowAlignment,
    wgpu::FeatureName::DualSourceBlending,
    wgpu::FeatureName::FramebufferFetch,
    wgpu::FeatureName::ImplicitDeviceSynchronization,
    wgpu::FeatureName::MSAARenderToSingleSampled,
    wgpu::FeatureName::ShaderF16,
    wgpu::FeatureName::Subgroups,
    wgpu::FeatureName::TextureCompressionBC,
    wgpu::FeatureName::TextureFormatsTier1,
    wgpu::FeatureName::TimestampQuery,
    wgpu::FeatureName::TransientAttachments,
    wgpu::FeatureName::Unorm16TextureFormats,
    wgpu::FeatureName::RenderPassRenderArea,
};

// Dawn's own features Graphite reaches only on request.
constexpr const char *instanceToggles[] = {"allow_unsafe_apis"};
// Graphite's shaders are its own, so the bounds checks robustness adds
// guard nothing.
constexpr const char *enabledAdapterToggles[] = {"disable_robustness"};
// A Nucleus program ships no DXC, and one Windows installation may hold it
// where another does not: every program compiles with the FXC Windows
// holds.
constexpr const char *disabledAdapterToggles[] = {"use_dxc"};

wgpu::DawnTogglesDescriptor adapterToggles() {
    wgpu::DawnTogglesDescriptor toggles;
    toggles.enabledToggleCount = std::size(enabledAdapterToggles);
    toggles.enabledToggles = enabledAdapterToggles;
    toggles.disabledToggleCount = std::size(disabledAdapterToggles);
    toggles.disabledToggles = disabledAdapterToggles;
    return toggles;
}

wgpu::Adapter chooseAdapter(const dawn::native::Instance &instance) {
    wgpu::DawnTogglesDescriptor toggles = adapterToggles();
    wgpu::RequestAdapterOptions options;
    options.nextInChain = &toggles;
    options.backendType = wgpu::BackendType::D3D12;
    options.featureLevel = wgpu::FeatureLevel::Core;
    options.powerPreference = wgpu::PowerPreference::HighPerformance;
    for (const auto &candidate : instance.EnumerateAdapters(&options)) {
        wgpu::Adapter adapter = candidate.Get();
        wgpu::AdapterInfo info;
        if (adapter.GetInfo(&info) != wgpu::Status::Success) continue;
        if (info.adapterType != wgpu::AdapterType::CPU) return adapter;
    }
    return nullptr;
}

void recordError(DawnDevice::Impl *impl, wgpu::StringView message) {
    std::lock_guard lock(impl->errorsLock);
    impl->errors.emplace_back(message.data, message.length);
}

// Past this, a store leaves out the entries its device never asked for,
// which other versions of Dawn, the driver or the program left behind.
constexpr size_t pipelineFileLimit = 64 << 20;

std::string text(std::span<const std::byte> bytes) {
    return std::string(reinterpret_cast<const char *>(bytes.data()), bytes.size());
}

void appendSized(std::string &file, const std::string &bytes) {
    const uint64_t size = bytes.size();
    file.append(reinterpret_cast<const char *>(&size), sizeof(size));
    file.append(bytes);
}

/// Take one sized run of bytes from the front of `file`, or nothing when
/// the file ends inside it.
bool takeSized(std::string_view &file, std::string &bytes) {
    uint64_t size = 0;
    if (file.size() < sizeof(size)) return false;
    std::memcpy(&size, file.data(), sizeof(size));
    file.remove_prefix(sizeof(size));
    if (size > file.size()) return false;
    bytes.assign(file.substr(0, static_cast<size_t>(size)));
    file.remove_prefix(static_cast<size_t>(size));
    return true;
}

}  // namespace

// MARK: - Pipeline cache

void DawnPipelineCache::open(std::string path) {
    if (path.empty()) return;
    file_ = std::make_unique<FilePipelineStorage>(path, path);
    const sk_sp<SkData> data = file_->load();
    if (!data) return;
    std::string_view rest(static_cast<const char *>(data->data()), data->size());
    std::string key;
    Entry entry;
    while (takeSized(rest, key) && takeSized(rest, entry.value)) {
        entries_.insert_or_assign(std::move(key), std::move(entry));
    }
}

size_t DawnPipelineCache::load(std::span<const std::byte> key, std::span<std::byte> value) {
    std::lock_guard lock(lock_);
    const auto found = entries_.find(text(key));
    // Dawn asks for the size first, then for the bytes.
    if (found == entries_.end()) {
        if (value.empty()) ++use_.missed;
        return 0;
    }
    const std::string &bytes = found->second.value;
    if (value.empty()) return bytes.size();
    if (value.size() < bytes.size()) return 0;
    std::memcpy(value.data(), bytes.data(), bytes.size());
    found->second.used = true;
    ++use_.found;
    return bytes.size();
}

void DawnPipelineCache::store(
    std::span<const std::byte> key, std::span<const std::byte> value) {
    std::lock_guard lock(lock_);
    entries_.insert_or_assign(text(key), Entry{text(value), true});
    ++use_.stored;
    changed_ = true;
}

void DawnPipelineCache::sync() {
    std::string contents;
    {
        std::lock_guard lock(lock_);
        if (!file_ || !changed_) return;
        size_t size = 0;
        for (const auto &[key, entry] : entries_) {
            size += 2 * sizeof(uint64_t) + key.size() + entry.value.size();
        }
        contents.reserve(size);
        for (const auto &[key, entry] : entries_) {
            if (size > pipelineFileLimit && !entry.used) continue;
            appendSized(contents, key);
            appendSized(contents, entry.value);
        }
        changed_ = false;
    }
    file_->store(*SkData::MakeWithoutCopy(contents.data(), contents.size()));
}

uint64_t DawnPipelineCache::loadedBytes() const { return file_ ? file_->loaded : 0; }

DawnPipelineCacheUse DawnPipelineCache::use() const {
    std::lock_guard lock(lock_);
    return use_;
}

// MARK: - Device

DawnDevice::DawnDevice(std::shared_ptr<Impl> impl) noexcept : impl_(std::move(impl)) {}

bool DawnDevice::isValid() const noexcept { return impl_ && impl_->device; }

void *DawnDevice::d3d12Device() const noexcept {
    if (!isValid()) return nullptr;
    // The device holds the reference the returned pointer borrows.
    return dawn::native::d3d12::GetD3D12Device(impl_->device.Get()).Get();
}

bool DawnDevice::isLost() const noexcept {
    return !impl_ || impl_->lost.load(std::memory_order_relaxed);
}

void DawnDevice::loseDevice() const noexcept {
    if (!isValid()) return;
    impl_->device.ForceLoss(wgpu::DeviceLostReason::Unknown, "A fault fixture lost the device.");
}

std::vector<std::string> DawnDevice::takeErrors() const noexcept {
    if (!impl_) return {};
    std::lock_guard lock(impl_->errorsLock);
    return std::exchange(impl_->errors, {});
}

DawnPipelineCacheUse DawnDevice::pipelineCacheUse() const noexcept {
    return impl_ ? impl_->pipelines.use() : DawnPipelineCacheUse{};
}

uint64_t DawnDevice::allocatedBytes() const noexcept {
    if (!isValid()) return 0;
    return dawn::native::GetAllocatorMemoryInfo(impl_->device.Get()).totalAllocatedMemory;
}

DawnDevice makeDawnDevice(const char *pipelineCachePath) noexcept {
    auto impl = std::make_shared<DawnDevice::Impl>();
    impl->pipelines.open(pipelineCachePath != nullptr ? pipelineCachePath : "");
    static const auto timedWaitAny = wgpu::InstanceFeatureName::TimedWaitAny;
    wgpu::DawnTogglesDescriptor instanceToggleList;
    instanceToggleList.enabledToggleCount = std::size(instanceToggles);
    instanceToggleList.enabledToggles = instanceToggles;
    wgpu::InstanceDescriptor instanceDescriptor;
    instanceDescriptor.nextInChain = &instanceToggleList;
    instanceDescriptor.requiredFeatureCount = 1;
    instanceDescriptor.requiredFeatures = &timedWaitAny;
    impl->instance = std::make_unique<dawn::native::Instance>(&instanceDescriptor);

    wgpu::Adapter adapter = chooseAdapter(*impl->instance);
    if (!adapter) return DawnDevice(nullptr);
    std::vector<wgpu::FeatureName> features;
    for (auto feature : preferredFeatures) {
        if (adapter.HasFeature(feature)) features.push_back(feature);
    }
    wgpu::Limits limits;
    adapter.GetLimits(&limits);
    wgpu::DawnTogglesDescriptor toggles = adapterToggles();
    wgpu::DawnCacheDeviceDescriptor cache;
    cache.nextInChain = &toggles;
    cache.SetDawnLoadCacheDataCallback(
        [](std::span<const std::byte> key, std::span<std::byte> value,
           DawnPipelineCache *pipelines) { return pipelines->load(key, value); },
        &impl->pipelines);
    cache.SetDawnStoreCacheDataCallback(
        [](std::span<const std::byte> key, std::span<const std::byte> value,
           DawnPipelineCache *pipelines) { pipelines->store(key, value); },
        &impl->pipelines);
    wgpu::DeviceDescriptor descriptor;
    descriptor.nextInChain = &cache;
    descriptor.requiredFeatureCount = features.size();
    descriptor.requiredFeatures = features.data();
    descriptor.requiredLimits = &limits;
    // The impl outlives the device, which calls these until it is
    // destroyed.
    descriptor.SetDeviceLostCallback(
        wgpu::CallbackMode::AllowSpontaneous,
        [](const wgpu::Device &, wgpu::DeviceLostReason reason, wgpu::StringView message,
           DawnDevice::Impl *impl) {
            if (reason == wgpu::DeviceLostReason::Destroyed) return;
            impl->lost.store(true, std::memory_order_relaxed);
            recordError(impl, message);
        },
        impl.get());
    descriptor.SetUncapturedErrorCallback(
        [](const wgpu::Device &, wgpu::ErrorType, wgpu::StringView message,
           DawnDevice::Impl *impl) { recordError(impl, message); },
        impl.get());
    impl->device = adapter.CreateDevice(&descriptor);
    if (!impl->device) return DawnDevice(nullptr);
    return DawnDevice(std::move(impl));
}

}  // namespace nucleus::skia

#endif
