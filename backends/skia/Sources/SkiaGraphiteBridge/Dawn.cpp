// A Dawn device on a D3D12 adapter, which Graphite draws through on Windows.

#if defined(_WIN32)

#include "DawnPriv.hpp"
#include "DrawingPriv.hpp"

#include <cstring>
#include <iterator>
#include <utility>

#include "include/core/SkColorSpace.h"
#include "include/gpu/graphite/BackendTexture.h"
#include "include/gpu/graphite/Image.h"
#include "include/gpu/graphite/Recorder.h"
#include "include/gpu/graphite/Surface.h"
#include "include/gpu/graphite/dawn/DawnGraphiteTypes.h"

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

// Without both, the device imports no texture.
constexpr wgpu::FeatureName sharingFeatures[] = {
    wgpu::FeatureName::SharedTextureMemoryD3D12Resource,
    wgpu::FeatureName::SharedFenceDXGISharedHandle,
};

// Dawn keeps its own features, and textures it did not make, behind this.
constexpr const char *instanceToggles[] = {"allow_unsafe_apis"};
// Graphite's shaders are its own, so the bounds checks robustness adds
// guard nothing. Timestamps stay in the queue's ticks at full precision:
// Dawn converts and quantizes them with a shader that Proton's FXC refuses,
// which loses the device.
constexpr const char *enabledAdapterToggles[] = {
    "disable_robustness", "disable_timestamp_query_conversion"};
// A Nucleus program ships no DXC, and one Windows installation may hold it
// where another does not: every program compiles with the FXC Windows
// holds.
constexpr const char *disabledAdapterToggles[] = {"use_dxc", "timestamp_quantization"};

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

uint64_t DawnDevice::Impl::nanoseconds(uint64_t ticks) {
    if (ticksPerSecond == 0) {
        D3D12_COMMAND_QUEUE_DESC description{};
        description.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
        Microsoft::WRL::ComPtr<ID3D12CommandQueue> queue;
        UINT64 frequency = 0;
        if (FAILED(dawn::native::d3d12::GetD3D12Device(device.Get())
                       ->CreateCommandQueue(&description, IID_PPV_ARGS(&queue))) ||
            FAILED(queue->GetTimestampFrequency(&frequency)) || frequency == 0) {
            return 0;
        }
        ticksPerSecond = frequency;
    }
    return static_cast<uint64_t>(
        static_cast<double>(ticks) * 1e9 / static_cast<double>(ticksPerSecond));
}

void DawnDevice::reset() noexcept { impl_.reset(); }

void DawnDevice::loseDevice() const noexcept {
    if (!isValid()) return;
    impl_->device.ForceLoss(wgpu::DeviceLostReason::Unknown, "A fault fixture lost the device.");
}

void DawnDevice::waitForIdle() const noexcept {
    interopVoid([&] {
        if (!isValid()) return;
        const wgpu::Future done = impl_->device.GetQueue().OnSubmittedWorkDone(
            wgpu::CallbackMode::WaitAnyOnly, [](wgpu::QueueWorkDoneStatus, wgpu::StringView) {});
        wgpu::Instance(impl_->instance->Get()).WaitAny(done, UINT64_MAX);
    });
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
    impl->shares = true;
    for (auto feature : sharingFeatures) impl->shares &= adapter.HasFeature(feature);
    if (impl->shares) {
        features.insert(features.end(), std::begin(sharingFeatures), std::end(sharingFeatures));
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

// MARK: - Shared textures

namespace {

/// Whether `child` was made by Dawn's `ID3D12Device`.
template <typename Child>
bool isOwned(const wgpu::Device &device, Child *child) {
    Microsoft::WRL::ComPtr<ID3D12Device> owner;
    return SUCCEEDED(child->GetDevice(IID_PPV_ARGS(&owner))) &&
           owner == dawn::native::d3d12::GetD3D12Device(device.Get());
}

/// Whether Dawn imports a texture described so without losing the device.
bool isShareable(const D3D12_RESOURCE_DESC &desc, uint32_t limit) {
    constexpr auto flags =
        D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET | D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS;
    return desc.Dimension == D3D12_RESOURCE_DIMENSION_TEXTURE2D && desc.DepthOrArraySize == 1 &&
           desc.MipLevels == 1 && desc.SampleDesc.Count == 1 &&
           desc.Format == DXGI_FORMAT_B8G8R8A8_UNORM && (desc.Flags & flags) == flags &&
           desc.Width <= limit && desc.Height <= limit;
}

}  // namespace

wgpu::SharedFence DawnFences::import(const wgpu::Device &device, ID3D12Fence *fence) {
    for (const auto &[native, shared] : fences_) {
        if (native.Get() == fence) return shared;
    }
    if (fence == nullptr || !isOwned(device, fence)) return nullptr;
    HANDLE handle = nullptr;
    if (FAILED(dawn::native::d3d12::GetD3D12Device(device.Get())
                   ->CreateSharedHandle(fence, nullptr, GENERIC_ALL, nullptr, &handle))) {
        return nullptr;
    }
    wgpu::SharedFenceDXGISharedHandleDescriptor source;
    source.handle = handle;
    wgpu::SharedFenceDescriptor descriptor;
    descriptor.nextInChain = &source;
    wgpu::SharedFence shared = device.ImportSharedFence(&descriptor);
    // Dawn keeps a handle of its own.
    CloseHandle(handle);
    if (shared) add(fence, shared);
    return shared;
}

ID3D12Fence *DawnFences::native(const wgpu::Device &device, const wgpu::SharedFence &fence) {
    for (const auto &[native, shared] : fences_) {
        if (shared.Get() == fence.Get()) return native.Get();
    }
    // The fence owns the handle it exports.
    wgpu::SharedFenceDXGISharedHandleExportInfo handle;
    wgpu::SharedFenceExportInfo info;
    info.nextInChain = &handle;
    fence.ExportInfo(&info);
    Native native;
    if (info.type != wgpu::SharedFenceType::DXGISharedHandle || handle.handle == nullptr ||
        FAILED(dawn::native::d3d12::GetD3D12Device(device.Get())
                   ->OpenSharedHandle(handle.handle, IID_PPV_ARGS(&native)))) {
        return nullptr;
    }
    add(native, fence);
    return native.Get();
}

void DawnFences::add(Native native, wgpu::SharedFence shared) {
    // One fence of Dawn's and one of each owner's queue are in use at once,
    // and an owner's goes with its generation.
    constexpr size_t limit = 8;
    if (fences_.size() == limit) fences_.erase(fences_.begin());
    fences_.emplace_back(std::move(native), std::move(shared));
}

DawnSharedTexture DawnDevice::importTexture(void *resource) const noexcept {
    return interopOr(DawnSharedTexture(nullptr), [&] {
        if (!isValid() || isLost() || !impl_->shares || resource == nullptr) {
            return DawnSharedTexture(nullptr);
        }
        auto *texture = static_cast<ID3D12Resource *>(resource);
        wgpu::Limits limits;
        impl_->device.GetLimits(&limits);
        if (!isOwned(impl_->device, texture) ||
            !isShareable(texture->GetDesc(), limits.maxTextureDimension2D)) {
            return DawnSharedTexture(nullptr);
        }
        dawn::native::d3d12::SharedTextureMemoryD3D12ResourceDescriptor source;
        source.resource = texture;
        wgpu::SharedTextureMemoryDescriptor descriptor;
        descriptor.nextInChain = &source;
        auto impl = std::make_shared<DawnSharedTexture::Impl>();
        impl->device = impl_;
        impl->memory = impl_->device.ImportSharedTextureMemory(&descriptor);
        if (!impl->memory || isLost()) return DawnSharedTexture(nullptr);
        impl->texture = impl->memory.CreateTexture();
        if (!impl->texture) return DawnSharedTexture(nullptr);
        return DawnSharedTexture(std::move(impl));
    });
}

DawnSharedTexture::DawnSharedTexture(std::shared_ptr<Impl> impl) noexcept
    : impl_(std::move(impl)) {}

bool DawnSharedTexture::isValid() const noexcept { return impl_ != nullptr; }

bool DawnSharedTexture::beginAccess(DawnFencePoint after) const noexcept {
    return interopOr(false, [&] {
        if (!impl_ || impl_->open || impl_->retired || impl_->device->lost) return false;
        const wgpu::SharedFence fence = impl_->device->fences.import(
            impl_->device->device, static_cast<ID3D12Fence *>(after.fence));
        if (!fence) return false;
        wgpu::SharedTextureMemoryBeginAccessDescriptor descriptor;
        // The owner's last work drew the whole texture.
        descriptor.initialized = true;
        descriptor.fenceCount = 1;
        descriptor.fences = &fence;
        descriptor.signaledValueCount = 1;
        descriptor.signaledValues = &after.value;
        impl_->open =
            impl_->memory.BeginAccess(impl_->texture, &descriptor) == wgpu::Status::Success;
        return impl_->open;
    });
}

DawnAccessEnd DawnSharedTexture::Impl::end() {
    DawnAccessEnd result;
    if (!open) return result;
    open = false;
    wgpu::SharedTextureMemoryEndAccessState state;
    result.intact = memory.EndAccess(texture, &state) == wgpu::Status::Success &&
                    state.initialized && !device->lost;
    for (size_t index = 0; index < state.fenceCount; ++index) {
        ID3D12Fence *fence = device->fences.native(device->device, state.fences[index]);
        if (fence == nullptr) {
            // The owner cannot wait for the turn, so it cannot use what it drew.
            result.intact = false;
            continue;
        }
        result.waits.push_back({fence, state.signaledValues[index]});
    }
    return result;
}

DawnAccessEnd DawnSharedTexture::endAccess() const noexcept {
    return interopOr(DawnAccessEnd{}, [&] { return impl_ ? impl_->end() : DawnAccessEnd{}; });
}

void DawnSharedTexture::retire() const noexcept {
    if (impl_) impl_->retired = true;
}

Surface Recorder::wrapSharedSurface(const DawnSharedTexture &texture) const noexcept {
    return interopOr(Surface(nullptr), [&] {
        DawnSharedTexture::Impl *shared = GraphiteInternalAccess::get(texture);
        if (!isValid() || !shared || shared->retired || shared->device != impl_->dawn()) {
            return Surface(nullptr);
        }
        auto impl = std::make_shared<Surface::Impl>();
        impl->recorder = impl_;
        impl->surface = SkSurfaces::WrapBackendTexture(
            impl_->recorder.get(),
            skgpu::graphite::BackendTextures::MakeDawn(shared->texture.Get()),
            workingColorSpace(), /*props=*/nullptr);
        if (!impl->surface) return Surface(nullptr);
        return Surface(std::move(impl));
    });
}

Image Recorder::wrapSharedImage(const DawnSharedTexture &texture) const noexcept {
    return interopOr(Image(nullptr), [&] {
        DawnSharedTexture::Impl *shared = GraphiteInternalAccess::get(texture);
        if (!isValid() || !shared || shared->retired || shared->device != impl_->dawn()) {
            return Image(nullptr);
        }
        return wrapImage(
            SkImages::WrapTexture(
                impl_->recorder.get(),
                skgpu::graphite::BackendTextures::MakeDawn(shared->texture.Get()),
                kBGRA_8888_SkColorType, kPremul_SkAlphaType, workingColorSpace()),
            impl_);
    });
}

}  // namespace nucleus::skia

#endif
