// A Dawn device on a D3D12 adapter, which Graphite draws through on Windows.

#if defined(_WIN32)

#include "DawnPriv.hpp"
#include "DrawingPriv.hpp"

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

wgpu::Adapter chooseAdapter(const dawn::native::Instance &instance, DawnAdapter preference) {
    wgpu::DawnTogglesDescriptor toggles = adapterToggles();
    wgpu::RequestAdapterOptions options;
    options.nextInChain = &toggles;
    options.backendType = wgpu::BackendType::D3D12;
    options.featureLevel = wgpu::FeatureLevel::Core;
    options.powerPreference = wgpu::PowerPreference::HighPerformance;
    options.forceFallbackAdapter = preference == DawnAdapter::software;
    for (const auto &candidate : instance.EnumerateAdapters(&options)) {
        wgpu::Adapter adapter = candidate.Get();
        wgpu::AdapterInfo info;
        if (adapter.GetInfo(&info) != wgpu::Status::Success) continue;
        const bool software = info.adapterType == wgpu::AdapterType::CPU;
        if (software == (preference == DawnAdapter::software)) return adapter;
    }
    return nullptr;
}

void recordError(DawnDevice::Impl *impl, wgpu::StringView message) {
    std::lock_guard lock(impl->errorsLock);
    impl->errors.emplace_back(message.data, message.length);
}

}  // namespace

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

DawnDevice makeDawnDevice(DawnAdapter preference) noexcept {
    auto impl = std::make_shared<DawnDevice::Impl>();
    static const auto timedWaitAny = wgpu::InstanceFeatureName::TimedWaitAny;
    wgpu::DawnTogglesDescriptor instanceToggleList;
    instanceToggleList.enabledToggleCount = std::size(instanceToggles);
    instanceToggleList.enabledToggles = instanceToggles;
    wgpu::InstanceDescriptor instanceDescriptor;
    instanceDescriptor.nextInChain = &instanceToggleList;
    instanceDescriptor.requiredFeatureCount = 1;
    instanceDescriptor.requiredFeatures = &timedWaitAny;
    impl->instance = std::make_unique<dawn::native::Instance>(&instanceDescriptor);

    wgpu::Adapter adapter = chooseAdapter(*impl->instance, preference);
    if (!adapter) return DawnDevice(nullptr);
    std::vector<wgpu::FeatureName> features;
    for (auto feature : preferredFeatures) {
        if (adapter.HasFeature(feature)) features.push_back(feature);
    }
    wgpu::Limits limits;
    adapter.GetLimits(&limits);
    wgpu::DawnTogglesDescriptor toggles = adapterToggles();
    wgpu::DeviceDescriptor descriptor;
    descriptor.nextInChain = &toggles;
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
