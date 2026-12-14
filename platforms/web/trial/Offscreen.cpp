// Linux-only independent reference for the Swift browser batch in run.js.
#include <cassert>
#include <cstdio>
#include <fstream>
#include <string>
#include <webgpu/wgpu.h>

static void verify(const char* expected) {
    auto instance = wgpuCreateInstance(nullptr);
    auto options = WGPU_REQUEST_ADAPTER_OPTIONS_INIT;
    options.backendType = WGPUBackendType_Vulkan;
    WGPUAdapter adapter = nullptr;
    auto request = WGPU_REQUEST_ADAPTER_CALLBACK_INFO_INIT;
    request.mode = WGPUCallbackMode_AllowSpontaneous;
    request.userdata1 = &adapter;
    request.callback = [](WGPURequestAdapterStatus status, WGPUAdapter a, WGPUStringView, void* p,
                          void*) {
        assert(status == WGPURequestAdapterStatus_Success);
        *static_cast<WGPUAdapter*>(p) = a;
    };
    // This pinned native provider completes both requests inline.
    wgpuInstanceRequestAdapter(instance, &options, request);
    assert(adapter);
    auto info = WGPU_ADAPTER_INFO_INIT;
    auto status = wgpuAdapterGetInfo(adapter, &info);
    assert(status == WGPUStatus_Success && info.backendType == WGPUBackendType_Vulkan);
    std::string name(info.device.data, info.device.length);
    printf("Vulkan %s, vendor %x\n", name.c_str(), info.vendorID);
    assert(info.adapterType == WGPUAdapterType_DiscreteGPU && info.vendorID == 0x10de &&
           name == expected);
    wgpuAdapterInfoFreeMembers(info);

    WGPUDevice device = nullptr;
    auto create = WGPU_REQUEST_DEVICE_CALLBACK_INFO_INIT;
    create.mode = WGPUCallbackMode_AllowSpontaneous;
    create.userdata1 = &device;
    create.callback = [](WGPURequestDeviceStatus status, WGPUDevice d, WGPUStringView, void* p,
                         void*) {
        assert(status == WGPURequestDeviceStatus_Success);
        *static_cast<WGPUDevice*>(p) = d;
    };
    bool lost = false;
    auto config = WGPU_DEVICE_DESCRIPTOR_INIT;
    config.uncapturedErrorCallbackInfo.userdata1 = &lost;
    config.uncapturedErrorCallbackInfo.callback = [](WGPUDevice const*, WGPUErrorType type,
                                                     WGPUStringView msg, void* p, void*) {
        assert(type == WGPUErrorType_Validation &&
               std::string(msg.data, msg.length).find("Parent device is lost") !=
                   std::string::npos);
        *static_cast<bool*>(p) = true;
    };
    wgpuAdapterRequestDevice(adapter, &config, create);
    assert(device);
    auto queue = wgpuDeviceGetQueue(device);
    std::ifstream file("/trial/blend.wgsl");
    std::string source(std::istreambuf_iterator<char>{file}, {});
    assert(!source.empty());
    auto code = WGPU_SHADER_SOURCE_WGSL_INIT;
    code.code = {source.data(), source.size()};
    auto desc = WGPU_SHADER_MODULE_DESCRIPTOR_INIT;
    desc.nextInChain = &code.chain;
    auto shader = wgpuDeviceCreateShaderModule(device, &desc);
    auto blend = WGPU_BLEND_STATE_INIT;
    blend.color.srcFactor = blend.alpha.srcFactor = WGPUBlendFactor_One;
    blend.color.dstFactor = blend.alpha.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha;
    auto target = WGPU_COLOR_TARGET_STATE_INIT;
    target.format = WGPUTextureFormat_RGBA8Unorm;
    target.blend = &blend;
    auto fragment = WGPU_FRAGMENT_STATE_INIT;
    fragment.module = shader;
    fragment.entryPoint = {"fs", 2};
    fragment.targetCount = 1;
    fragment.targets = &target;
    auto pipelineDesc = WGPU_RENDER_PIPELINE_DESCRIPTOR_INIT;
    pipelineDesc.vertex.module = shader;
    pipelineDesc.vertex.entryPoint = {"vs", 2};
    pipelineDesc.fragment = &fragment;
    auto pipeline = wgpuDeviceCreateRenderPipeline(device, &pipelineDesc);
    auto layout = wgpuRenderPipelineGetBindGroupLayout(pipeline, 0);
    auto texture = WGPU_TEXTURE_DESCRIPTOR_INIT;
    texture.size = {1, 1, 1};
    texture.format = target.format;
    texture.usage = WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst;
    auto src = wgpuDeviceCreateTexture(device, &texture);
    auto entry = WGPU_BIND_GROUP_ENTRY_INIT;
    entry.textureView = wgpuTextureCreateView(src, nullptr);
    auto group = WGPU_BIND_GROUP_DESCRIPTOR_INIT;
    group.layout = layout;
    group.entryCount = 1;
    group.entries = &entry;
    auto binding = wgpuDeviceCreateBindGroup(device, &group);
    auto image = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    image.texture = src;
    const uint8_t pixel[] = {128, 0, 0, 128};
    auto upload = WGPU_TEXEL_COPY_BUFFER_LAYOUT_INIT;
    wgpuQueueWriteTexture(queue, &image, pixel, sizeof(pixel), &upload, &texture.size);

    for (unsigned scale : {1u, 2u}) {
        texture.size = {128 * scale, 96 * scale, 1};
        texture.usage = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc;
        image.texture = wgpuDeviceCreateTexture(device, &texture);
        auto attachment = WGPU_RENDER_PASS_COLOR_ATTACHMENT_INIT;
        attachment.view = wgpuTextureCreateView(image.texture, nullptr);
        attachment.loadOp = WGPULoadOp_Clear;
        attachment.storeOp = WGPUStoreOp_Store;
        attachment.clearValue = {0, 0, 1, 1};
        auto pass = WGPU_RENDER_PASS_DESCRIPTOR_INIT;
        pass.colorAttachmentCount = 1;
        pass.colorAttachments = &attachment;
        auto encoder = wgpuDeviceCreateCommandEncoder(device, nullptr);
        auto render = wgpuCommandEncoderBeginRenderPass(encoder, &pass);
        wgpuRenderPassEncoderSetPipeline(render, pipeline);
        wgpuRenderPassEncoderSetBindGroup(render, 0, binding, 0, nullptr);
        wgpuRenderPassEncoderDraw(render, 3, 1, 0, 0);
        wgpuRenderPassEncoderEnd(render);
        wgpuRenderPassEncoderRelease(render);
        auto buffer = WGPU_BUFFER_DESCRIPTOR_INIT;
        buffer.usage = WGPUBufferUsage_MapRead | WGPUBufferUsage_CopyDst;
        buffer.size = texture.size.width * texture.size.height * 4;
        auto read = WGPU_TEXEL_COPY_BUFFER_INFO_INIT;
        read.layout.bytesPerRow = texture.size.width * 4;
        read.buffer = wgpuDeviceCreateBuffer(device, &buffer);
        wgpuCommandEncoderCopyTextureToBuffer(encoder, &image, &read, &texture.size);
        auto commands = wgpuCommandEncoderFinish(encoder, nullptr);
        wgpuQueueSubmit(queue, 1, &commands);
        auto map = WGPU_BUFFER_MAP_CALLBACK_INFO_INIT;
        map.mode = WGPUCallbackMode_AllowProcessEvents;
        bool mapped = false;
        map.userdata1 = &mapped;
        map.callback = [](WGPUMapAsyncStatus status, WGPUStringView, void* p, void*) {
            assert(status == WGPUMapAsyncStatus_Success);
            *static_cast<bool*>(p) = true;
        };
        wgpuBufferMapAsync(read.buffer, WGPUMapMode_Read, 0, buffer.size, map);
        wgpuDevicePoll(device, true, nullptr);
        assert(mapped);
        auto bytes =
            static_cast<const uint8_t*>(wgpuBufferGetConstMappedRange(read.buffer, 0, buffer.size));
        for (size_t i = 0; i < buffer.size; i += 4)
            assert(bytes[i] == 128 && bytes[i + 1] == 0 && bytes[i + 2] == 127 &&
                   bytes[i + 3] == 255);
        printf("%ux%u verified RGBA 128 0 127 255\n", texture.size.width, texture.size.height);
        wgpuBufferUnmap(read.buffer);
        wgpuBufferRelease(read.buffer);
        wgpuCommandBufferRelease(commands);
        wgpuCommandEncoderRelease(encoder);
        wgpuTextureViewRelease(attachment.view);
        wgpuTextureRelease(image.texture);
    }
    wgpuBindGroupRelease(binding);
    wgpuTextureViewRelease(entry.textureView);
    wgpuTextureRelease(src);
    wgpuBindGroupLayoutRelease(layout);
    wgpuRenderPipelineRelease(pipeline);
    wgpuShaderModuleRelease(shader);
    wgpuQueueRelease(queue);
    auto bufferForLoss = WGPU_BUFFER_DESCRIPTOR_INIT;
    bufferForLoss.size = 4;
    bufferForLoss.usage = WGPUBufferUsage_CopyDst;
    wgpuDeviceDestroy(device);
    // This provider reports post-destroy use as an uncaptured validation error.
    auto discarded = wgpuDeviceCreateBuffer(device, &bufferForLoss);
    if (discarded)
        wgpuBufferRelease(discarded);
    wgpuDevicePoll(device, true, nullptr);
    assert(lost);
    wgpuDeviceRelease(device);
    wgpuAdapterRelease(adapter);
    wgpuInstanceRelease(instance);
}

int main(int argc, char** argv) {
    assert(argc == 2);
    verify(argv[1]);
    verify(argv[1]);
}
