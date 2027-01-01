#include "WindowsGraphicsLoader.h"
#include "VulkanC.h"

// Windows installs the Vulkan loader with a graphics driver, so a computer may
// lack it. Resolve its entry points on first use, including calls from the
// statically linked Skia: the application then starts and reports the missing
// API itself. A loaded driver remains resident for the process lifetime.
static INIT_ONCE vkOnce = INIT_ONCE_STATIC_INIT;

static BOOL CALLBACK load(INIT_ONCE *once, void *name, void **result) {
    (void)once;
    *result = LoadLibraryExW(name, NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    return *result != NULL;
}

static FARPROC resolve(const char *entry) {
    void *loaded = NULL;
    if (!InitOnceExecuteOnce(&vkOnce, load, (void *)L"vulkan-1.dll", &loaded)) {
        return NULL;
    }
    // InitOnce owns the published module handle. No mutable per-call
    // dispatch table is needed.
    return GetProcAddress(loaded, entry);
}

void bitmeadow_windows_graphics_loader(void) {}

#define VK(name) ((PFN_##name)resolve(#name))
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

// COFF code may reference either the function or its import address.
__typeof__(&vkGetInstanceProcAddr) const __imp_vkGetInstanceProcAddr = vkGetInstanceProcAddr;
__typeof__(&vkGetDeviceProcAddr) const __imp_vkGetDeviceProcAddr = vkGetDeviceProcAddr;
__typeof__(&vkDestroyInstance) const __imp_vkDestroyInstance = vkDestroyInstance;
__typeof__(&vkDestroyDevice) const __imp_vkDestroyDevice = vkDestroyDevice;
