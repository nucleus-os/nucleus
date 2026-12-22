#include "WindowsGraphicsLoader.h"
#include "VulkanC.h"
#include <d3d12.h>
#include <dxgi1_3.h>

// The loader libraries are optional. Resolve their entry points only on
// calls to that API, including calls from the statically linked Skia and
// Dawn. A loaded driver remains resident for the process lifetime.
static INIT_ONCE vkOnce = INIT_ONCE_STATIC_INIT;
static INIT_ONCE dxgiOnce = INIT_ONCE_STATIC_INIT;
static INIT_ONCE d3dOnce = INIT_ONCE_STATIC_INIT;

static BOOL CALLBACK load(INIT_ONCE *once, void *name, void **result) {
    (void)once;
    *result = LoadLibraryExW(name, NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    return *result != NULL;
}

static FARPROC resolve(INIT_ONCE *once, const wchar_t *library, const char *entry) {
    void *loaded = NULL;
    if (!InitOnceExecuteOnce(once, load, (void *)library, &loaded)) {
        return NULL;
    }
    // InitOnce owns the published module handle. No mutable per-call
    // dispatch table is needed.
    return GetProcAddress(loaded, entry);
}

void nucleus_windows_graphics_loader(void) {}

#define VK(name) ((PFN_##name)resolve(&vkOnce, L"vulkan-1.dll", #name))
PFN_vkVoidFunction VKAPI_CALL vkGetInstanceProcAddr(VkInstance instance, const char *name) {
    PFN_vkGetInstanceProcAddr call = VK(vkGetInstanceProcAddr);
    return call ? call(instance, name) : NULL;
}
PFN_vkVoidFunction VKAPI_CALL vkGetDeviceProcAddr(VkDevice device, const char *name) {
    PFN_vkGetDeviceProcAddr call = VK(vkGetDeviceProcAddr);
    return call ? call(device, name) : NULL;
}
void VKAPI_CALL vkDestroyDevice(VkDevice device, const VkAllocationCallbacks *allocator) {
    PFN_vkDestroyDevice call = VK(vkDestroyDevice);
    if (call) call(device, allocator);
}
void VKAPI_CALL vkDestroyInstance(VkInstance instance, const VkAllocationCallbacks *allocator) {
    PFN_vkDestroyInstance call = VK(vkDestroyInstance);
    if (call) call(instance, allocator);
}

HRESULT WINAPI CreateDXGIFactory2(UINT flags, REFIID iid, void **factory) {
    typedef HRESULT (WINAPI *Factory)(UINT, REFIID, void **);
    Factory call = (Factory)resolve(&dxgiOnce, L"dxgi.dll", "CreateDXGIFactory2");
    return call ? call(flags, iid, factory) : HRESULT_FROM_WIN32(ERROR_MOD_NOT_FOUND);
}
HRESULT WINAPI D3D12CreateDevice(IUnknown *adapter, D3D_FEATURE_LEVEL level, REFIID iid, void **device) {
    PFN_D3D12_CREATE_DEVICE call = (PFN_D3D12_CREATE_DEVICE)resolve(&d3dOnce, L"d3d12.dll", "D3D12CreateDevice");
    return call ? call(adapter, level, iid, device) : HRESULT_FROM_WIN32(ERROR_MOD_NOT_FOUND);
}
HRESULT WINAPI D3D12SerializeRootSignature(const D3D12_ROOT_SIGNATURE_DESC *desc, D3D_ROOT_SIGNATURE_VERSION version, ID3DBlob **blob, ID3DBlob **error) {
    PFN_D3D12_SERIALIZE_ROOT_SIGNATURE call = (PFN_D3D12_SERIALIZE_ROOT_SIGNATURE)resolve(&d3dOnce, L"d3d12.dll", "D3D12SerializeRootSignature");
    return call ? call(desc, version, blob, error) : HRESULT_FROM_WIN32(ERROR_MOD_NOT_FOUND);
}

// COFF code may reference either the function or its import address.
__typeof__(&CreateDXGIFactory2) const __imp_CreateDXGIFactory2 = CreateDXGIFactory2;
__typeof__(&D3D12CreateDevice) const __imp_D3D12CreateDevice = D3D12CreateDevice;
__typeof__(&D3D12SerializeRootSignature) const __imp_D3D12SerializeRootSignature = D3D12SerializeRootSignature;
__typeof__(&vkGetInstanceProcAddr) const __imp_vkGetInstanceProcAddr = vkGetInstanceProcAddr;
__typeof__(&vkGetDeviceProcAddr) const __imp_vkGetDeviceProcAddr = vkGetDeviceProcAddr;
__typeof__(&vkDestroyInstance) const __imp_vkDestroyInstance = vkDestroyInstance;
__typeof__(&vkDestroyDevice) const __imp_vkDestroyDevice = vkDestroyDevice;
