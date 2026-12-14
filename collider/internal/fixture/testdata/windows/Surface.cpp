#define VK_NO_PROTOTYPES
#define VK_USE_PLATFORM_WIN32_KHR
#include <cstdio>
#include <cstring>
#include <vector>
#include <vulkan/vulkan.h>

#define REQUIRE(expr)                                                          \
  do {                                                                         \
    if (!(expr)) {                                                             \
      printf("failed %s\n", #expr);                                            \
      return 1;                                                                \
    }                                                                          \
  } while (0)
#define CHECK(call)                                                            \
  do {                                                                         \
    VkResult r = (call);                                                       \
    if (r != VK_SUCCESS) {                                                     \
      printf("%s returned %d\n", #call, r);                                    \
      return 1;                                                                \
    }                                                                          \
  } while (0)
#define LOAD(fn)                                                               \
  auto fn = reinterpret_cast<PFN_##fn>(get(instance, #fn));                    \
  REQUIRE(fn)

int main() {
  setvbuf(stdout, nullptr, _IONBF, 0);
  auto loader = LoadLibraryW(L"vulkan-1.dll");
  REQUIRE(loader);
  auto get = reinterpret_cast<PFN_vkGetInstanceProcAddr>(
      GetProcAddress(loader, "vkGetInstanceProcAddr"));
  REQUIRE(get);
  VkInstance instance = nullptr;
  LOAD(vkEnumerateInstanceVersion);
  uint32_t version = 0;
  CHECK(vkEnumerateInstanceVersion(&version));
  printf("loader %u.%u.%u\n", VK_VERSION_MAJOR(version),
         VK_VERSION_MINOR(version), VK_VERSION_PATCH(version));
  REQUIRE(version >= VK_API_VERSION_1_4);
  LOAD(vkCreateInstance);
  VkApplicationInfo app{VK_STRUCTURE_TYPE_APPLICATION_INFO};
  app.apiVersion = VK_API_VERSION_1_4;
  const char *layers[] = {"VK_KHR_surface", "VK_KHR_win32_surface"};
  VkInstanceCreateInfo info{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
  info.pApplicationInfo = &app;
  info.enabledExtensionCount = 2;
  info.ppEnabledExtensionNames = layers;
  CHECK(vkCreateInstance(&info, nullptr, &instance));
  LOAD(vkCreateWin32SurfaceKHR);
  LOAD(vkDestroySurfaceKHR);
  LOAD(vkDestroyInstance);
  LOAD(vkEnumeratePhysicalDevices);
  LOAD(vkGetPhysicalDeviceProperties);
  LOAD(vkGetPhysicalDeviceFeatures2);
  LOAD(vkGetPhysicalDeviceQueueFamilyProperties);
  LOAD(vkGetPhysicalDeviceSurfaceSupportKHR);
  LOAD(vkEnumerateDeviceExtensionProperties);
  VkWin32SurfaceCreateInfoKHR win{
      VK_STRUCTURE_TYPE_WIN32_SURFACE_CREATE_INFO_KHR};
  win.hinstance = GetModuleHandleW(nullptr);
  win.hwnd =
      CreateWindowW(L"STATIC", L"Probe", WS_VISIBLE | WS_OVERLAPPEDWINDOW, 0, 0,
                    320, 240, nullptr, nullptr, win.hinstance, nullptr);
  REQUIRE(win.hwnd);
  VkSurfaceKHR surface;
  CHECK(vkCreateWin32SurfaceKHR(instance, &win, nullptr, &surface));
  uint32_t count = 0;
  CHECK(vkEnumeratePhysicalDevices(instance, &count, nullptr));
  REQUIRE(count == 1);
  VkPhysicalDevice gpu;
  CHECK(vkEnumeratePhysicalDevices(instance, &count, &gpu));
  VkPhysicalDeviceProperties props;
  vkGetPhysicalDeviceProperties(gpu, &props);
  printf("device %s %u.%u\n", props.deviceName,
         VK_VERSION_MAJOR(props.apiVersion),
         VK_VERSION_MINOR(props.apiVersion));
  REQUIRE(props.vendorID == 0x10de);
  REQUIRE(props.apiVersion >= VK_API_VERSION_1_4);
  VkPhysicalDeviceVulkan12Features f12{
      VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
  VkPhysicalDeviceVulkan13Features f13{
      VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES, &f12};
  VkPhysicalDeviceFeatures2 features{
      VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, &f13};
  vkGetPhysicalDeviceFeatures2(gpu, &features);
  REQUIRE(f12.timelineSemaphore && f13.dynamicRendering &&
          f13.synchronization2);
  CHECK(vkEnumerateDeviceExtensionProperties(gpu, nullptr, &count, nullptr));
  std::vector<VkExtensionProperties> extensions(count);
  CHECK(vkEnumerateDeviceExtensionProperties(gpu, nullptr, &count,
                                             extensions.data()));
  const char *required[] = {"VK_KHR_swapchain", "VK_KHR_external_memory_win32",
                            "VK_KHR_external_semaphore_win32"};
  bool complete = true;
  for (auto name : required) {
    bool found = false;
    for (auto &e : extensions)
      found |= !strcmp(name, e.extensionName);
    printf("%s %d\n", name, found);
    complete &= found;
  }
  puts("querying surface support");
  vkGetPhysicalDeviceQueueFamilyProperties(gpu, &count, nullptr);
  std::vector<VkQueueFamilyProperties> queues(count);
  vkGetPhysicalDeviceQueueFamilyProperties(gpu, &count, queues.data());
  uint32_t family = 0;
  for (; family < count; ++family) {
    VkBool32 present = false;
    CHECK(vkGetPhysicalDeviceSurfaceSupportKHR(gpu, family, surface, &present));
    if (present && (queues[family].queueFlags & VK_QUEUE_GRAPHICS_BIT))
      break;
  }
  REQUIRE(family < count);
  REQUIRE(complete);
  LOAD(vkCreateDevice);
  LOAD(vkGetPhysicalDeviceSurfaceCapabilitiesKHR);
  LOAD(vkGetPhysicalDeviceSurfaceFormatsKHR);
  LOAD(vkGetDeviceProcAddr);
  float priority = 1;
  VkDeviceQueueCreateInfo q{VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO};
  q.queueFamilyIndex = family;
  q.queueCount = 1;
  q.pQueuePriorities = &priority;
  f12 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
  f12.timelineSemaphore = true;
  f13 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES, &f12};
  f13.synchronization2 = f13.dynamicRendering = true;
  VkDeviceCreateInfo dev{VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, &f13};
  dev.queueCreateInfoCount = 1;
  dev.pQueueCreateInfos = &q;
  dev.enabledExtensionCount = 3;
  dev.ppEnabledExtensionNames = required;
  VkDevice device;
  CHECK(vkCreateDevice(gpu, &dev, nullptr, &device));
#define DEVICE(fn)                                                             \
  auto fn = reinterpret_cast<PFN_##fn>(vkGetDeviceProcAddr(device, #fn));      \
  REQUIRE(fn)
  DEVICE(vkDestroyDevice);
  DEVICE(vkGetDeviceQueue);
  DEVICE(vkCreateSwapchainKHR);
  DEVICE(vkDestroySwapchainKHR);
  DEVICE(vkGetSwapchainImagesKHR);
  DEVICE(vkCreateCommandPool);
  DEVICE(vkDestroyCommandPool);
  DEVICE(vkAllocateCommandBuffers);
  DEVICE(vkCreateFence);
  DEVICE(vkDestroyFence);
  DEVICE(vkWaitForFences);
  DEVICE(vkAcquireNextImageKHR);
  DEVICE(vkBeginCommandBuffer);
  DEVICE(vkCmdPipelineBarrier2);
  DEVICE(vkCmdClearColorImage);
  DEVICE(vkEndCommandBuffer);
  DEVICE(vkQueueSubmit);
  DEVICE(vkQueuePresentKHR);
  DEVICE(vkQueueWaitIdle);
  VkQueue queue;
  vkGetDeviceQueue(device, family, 0, &queue);
  VkSurfaceCapabilitiesKHR caps;
  CHECK(vkGetPhysicalDeviceSurfaceCapabilitiesKHR(gpu, surface, &caps));
  REQUIRE(caps.supportedUsageFlags & VK_IMAGE_USAGE_TRANSFER_DST_BIT);
  CHECK(vkGetPhysicalDeviceSurfaceFormatsKHR(gpu, surface, &count, nullptr));
  REQUIRE(count);
  std::vector<VkSurfaceFormatKHR> formats(count);
  CHECK(vkGetPhysicalDeviceSurfaceFormatsKHR(gpu, surface, &count,
                                             formats.data()));
  VkSwapchainCreateInfoKHR swap{VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR};
  swap.surface = surface;
  swap.minImageCount = caps.minImageCount;
  swap.imageFormat = formats[0].format;
  swap.imageColorSpace = formats[0].colorSpace;
  swap.imageExtent = caps.currentExtent;
  swap.imageArrayLayers = 1;
  swap.imageUsage = VK_IMAGE_USAGE_TRANSFER_DST_BIT;
  swap.preTransform = caps.currentTransform;
  swap.compositeAlpha = VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
  swap.presentMode = VK_PRESENT_MODE_FIFO_KHR;
  VkSwapchainKHR chain;
  CHECK(vkCreateSwapchainKHR(device, &swap, nullptr, &chain));
  CHECK(vkGetSwapchainImagesKHR(device, chain, &count, nullptr));
  std::vector<VkImage> images(count);
  CHECK(vkGetSwapchainImagesKHR(device, chain, &count, images.data()));
  VkFenceCreateInfo fenceInfo{VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
  VkFence ready;
  CHECK(vkCreateFence(device, &fenceInfo, nullptr, &ready));
  uint32_t index;
  CHECK(
      vkAcquireNextImageKHR(device, chain, 3000000000, nullptr, ready, &index));
  CHECK(vkWaitForFences(device, 1, &ready, true, 3000000000));
  VkCommandPoolCreateInfo poolInfo{VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
  poolInfo.queueFamilyIndex = family;
  VkCommandPool pool;
  CHECK(vkCreateCommandPool(device, &poolInfo, nullptr, &pool));
  VkCommandBufferAllocateInfo alloc{
      VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};
  alloc.commandPool = pool;
  alloc.commandBufferCount = 1;
  VkCommandBuffer cmd;
  CHECK(vkAllocateCommandBuffers(device, &alloc, &cmd));
  VkCommandBufferBeginInfo begin{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
  CHECK(vkBeginCommandBuffer(cmd, &begin));
  VkImageMemoryBarrier2 barrier{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2};
  barrier.srcQueueFamilyIndex = barrier.dstQueueFamilyIndex =
      VK_QUEUE_FAMILY_IGNORED;
  barrier.dstStageMask = VK_PIPELINE_STAGE_2_CLEAR_BIT;
  barrier.dstAccessMask = VK_ACCESS_2_TRANSFER_WRITE_BIT;
  barrier.newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
  barrier.image = images[index];
  barrier.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};
  VkDependencyInfo dependency{VK_STRUCTURE_TYPE_DEPENDENCY_INFO};
  dependency.imageMemoryBarrierCount = 1;
  dependency.pImageMemoryBarriers = &barrier;
  vkCmdPipelineBarrier2(cmd, &dependency);
  VkClearColorValue color{{0.08f, 0.12f, 0.18f, 1.0f}};
  vkCmdClearColorImage(cmd, barrier.image, barrier.newLayout, &color, 1,
                       &barrier.subresourceRange);
  barrier.oldLayout = barrier.newLayout;
  barrier.newLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
  barrier.srcStageMask = barrier.dstStageMask;
  barrier.srcAccessMask = barrier.dstAccessMask;
  barrier.dstStageMask = barrier.dstAccessMask = 0;
  vkCmdPipelineBarrier2(cmd, &dependency);
  CHECK(vkEndCommandBuffer(cmd));
  VkSubmitInfo submit{VK_STRUCTURE_TYPE_SUBMIT_INFO};
  submit.commandBufferCount = 1;
  submit.pCommandBuffers = &cmd;
  CHECK(vkQueueSubmit(queue, 1, &submit, nullptr));
  CHECK(vkQueueWaitIdle(queue));
  VkPresentInfoKHR present{VK_STRUCTURE_TYPE_PRESENT_INFO_KHR};
  present.swapchainCount = 1;
  present.pSwapchains = &chain;
  present.pImageIndices = &index;
  CHECK(vkQueuePresentKHR(queue, &present));
  CHECK(vkQueueWaitIdle(queue));
  printf("presented %ux%u\n", swap.imageExtent.width, swap.imageExtent.height);
  DEVICE(vkCreateSemaphore);
  DEVICE(vkGetSemaphoreWin32HandleKHR);
  DEVICE(vkImportSemaphoreWin32HandleKHR);
  DEVICE(vkSignalSemaphore);
  DEVICE(vkWaitSemaphores);
  DEVICE(vkDestroySemaphore);
  const auto semType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_OPAQUE_WIN32_BIT;
  VkExportSemaphoreCreateInfo exportSem{
      VK_STRUCTURE_TYPE_EXPORT_SEMAPHORE_CREATE_INFO};
  exportSem.handleTypes = semType;
  VkSemaphoreTypeCreateInfo timeline{
      VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO, &exportSem};
  timeline.semaphoreType = VK_SEMAPHORE_TYPE_TIMELINE;
  VkSemaphoreCreateInfo semInfo{VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO,
                                &timeline};
  VkSemaphore a, b;
  CHECK(vkCreateSemaphore(device, &semInfo, nullptr, &a));
  timeline.pNext = nullptr;
  CHECK(vkCreateSemaphore(device, &semInfo, nullptr, &b));
  VkSemaphoreGetWin32HandleInfoKHR getSem{
      VK_STRUCTURE_TYPE_SEMAPHORE_GET_WIN32_HANDLE_INFO_KHR};
  getSem.semaphore = a;
  getSem.handleType = semType;
  VkImportSemaphoreWin32HandleInfoKHR importSem{
      VK_STRUCTURE_TYPE_IMPORT_SEMAPHORE_WIN32_HANDLE_INFO_KHR};
  importSem.semaphore = b;
  importSem.handleType = semType;
  CHECK(vkGetSemaphoreWin32HandleKHR(device, &getSem, &importSem.handle));
  CHECK(vkImportSemaphoreWin32HandleKHR(device, &importSem));
  REQUIRE(CloseHandle(importSem.handle));
  VkSemaphoreSignalInfo signal{VK_STRUCTURE_TYPE_SEMAPHORE_SIGNAL_INFO};
  signal.semaphore = a;
  signal.value = 7;
  CHECK(vkSignalSemaphore(device, &signal));
  VkSemaphoreWaitInfo wait{VK_STRUCTURE_TYPE_SEMAPHORE_WAIT_INFO};
  wait.semaphoreCount = 1;
  wait.pSemaphores = &b;
  wait.pValues = &signal.value;
  CHECK(vkWaitSemaphores(device, &wait, 3000000000));
  vkDestroySemaphore(device, b, nullptr);
  vkDestroySemaphore(device, a, nullptr);
  puts("timeline semaphore round trip ok");
  LOAD(vkGetPhysicalDeviceMemoryProperties);
  DEVICE(vkAllocateMemory);
  DEVICE(vkGetMemoryWin32HandleKHR);
  DEVICE(vkFreeMemory);
  DEVICE(vkMapMemory);
  DEVICE(vkUnmapMemory);
  VkPhysicalDeviceMemoryProperties memory;
  vkGetPhysicalDeviceMemoryProperties(gpu, &memory);
  uint32_t i = 0;
  const auto flags = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
                     VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
  for (; i < memory.memoryTypeCount; ++i)
    if ((memory.memoryTypes[i].propertyFlags & flags) == flags)
      break;
  REQUIRE(i < memory.memoryTypeCount);
  const auto memType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_WIN32_BIT;
  VkExportMemoryAllocateInfo exportMem{
      VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO};
  exportMem.handleTypes = memType;
  VkMemoryAllocateInfo allocation{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                                  &exportMem};
  allocation.memoryTypeIndex = i;
  allocation.allocationSize = 65536;
  VkDeviceMemory original, imported;
  CHECK(vkAllocateMemory(device, &allocation, nullptr, &original));
  VkMemoryGetWin32HandleInfoKHR getMem{
      VK_STRUCTURE_TYPE_MEMORY_GET_WIN32_HANDLE_INFO_KHR};
  getMem.memory = original;
  getMem.handleType = memType;
  VkImportMemoryWin32HandleInfoKHR importMem{
      VK_STRUCTURE_TYPE_IMPORT_MEMORY_WIN32_HANDLE_INFO_KHR};
  importMem.handleType = memType;
  CHECK(vkGetMemoryWin32HandleKHR(device, &getMem, &importMem.handle));
  allocation.pNext = &importMem;
  CHECK(vkAllocateMemory(device, &allocation, nullptr, &imported));
  REQUIRE(CloseHandle(importMem.handle));
  void *data;
  CHECK(vkMapMemory(device, original, 0, VK_WHOLE_SIZE, 0, &data));
  memset(data, 0x37, 65536);
  vkUnmapMemory(device, original);
  CHECK(vkMapMemory(device, imported, 0, VK_WHOLE_SIZE, 0, &data));
  for (size_t offset = 0; offset < 65536; ++offset)
    REQUIRE(static_cast<unsigned char *>(data)[offset] == 0x37);
  vkUnmapMemory(device, imported);
  vkFreeMemory(device, imported, nullptr);
  vkFreeMemory(device, original, nullptr);
  puts("shared allocation round trip ok");
  vkDestroyFence(device, ready, nullptr);
  vkDestroyCommandPool(device, pool, nullptr);
  vkDestroySwapchainKHR(device, chain, nullptr);
  vkDestroyDevice(device, nullptr);
  vkDestroySurfaceKHR(instance, surface, nullptr);
  vkDestroyInstance(instance, nullptr);
  REQUIRE(DestroyWindow(win.hwnd));
  puts("Vulkan surface ok");
}
