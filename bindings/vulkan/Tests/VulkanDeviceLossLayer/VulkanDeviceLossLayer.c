#define _GNU_SOURCE
#include "VulkanDeviceLossLayer.h"

#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "vulkan/vk_layer.h"

// The loader gives every dispatchable object of an instance, and of a
// device, the dispatch table of its owner as its first word: a physical
// device keys its instance, and a queue its device.
static void *key(const void *object) { return *(void *const *)object; }

typedef struct {
    void *key;
    VkInstance instance;
    PFN_vkGetInstanceProcAddr next;
    PFN_vkDestroyInstance destroy;
} Instance;

typedef struct {
    void *key;
    PFN_vkGetDeviceProcAddr next;
    PFN_vkDestroyDevice destroy;
    PFN_vkQueueSubmit queueSubmit;
    PFN_vkQueueSubmit2 queueSubmit2;
    PFN_vkQueueSubmit2 queueSubmit2KHR;
    PFN_vkQueueBindSparse queueBindSparse;
    PFN_vkQueueWaitIdle queueWaitIdle;
    PFN_vkDeviceWaitIdle deviceWaitIdle;
    PFN_vkWaitForFences waitForFences;
    PFN_vkGetFenceStatus getFenceStatus;
    PFN_vkWaitSemaphores waitSemaphores;
    PFN_vkWaitSemaphores waitSemaphoresKHR;
    PFN_vkGetSemaphoreCounterValue getSemaphoreCounterValue;
    PFN_vkGetSemaphoreCounterValue getSemaphoreCounterValueKHR;
    PFN_vkCreateImage createImage;
    PFN_vkDestroyImage destroyImage;
    PFN_vkAllocateMemory allocateMemory;
    atomic_bool lost;
    /// What of the device's work the test stopped: a `Stall`.
    atomic_int stall;
} Device;

enum { capacity = 16 };
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static Instance instances[capacity];
static Device devices[capacity];

static Instance *find_instance(void *wanted) {
    Instance *found = NULL;
    pthread_mutex_lock(&lock);
    for (int index = 0; index < capacity && found == NULL; index++) {
        if (instances[index].key == wanted) found = &instances[index];
    }
    pthread_mutex_unlock(&lock);
    return found;
}

// A device the layer did not create is a fault of the layer's own.
static Device *device_of(const void *object) {
    void *wanted = key(object);
    Device *found = NULL;
    pthread_mutex_lock(&lock);
    for (int index = 0; index < capacity && found == NULL; index++) {
        if (devices[index].key == wanted) found = &devices[index];
    }
    pthread_mutex_unlock(&lock);
    if (found == NULL) {
        fprintf(stderr, "%s: a call on a device it did not create\n", VULKAN_DEVICE_LOSS_LAYER_NAME);
        abort();
    }
    return found;
}

// MARK: - The test's request

static pthread_once_t trigger_once = PTHREAD_ONCE_INIT;
static char trigger[PATH_MAX];

static void find_trigger(void) {
    const char *directory = getenv(VULKAN_DEVICE_LOSS_DIRECTORY_VARIABLE);
    if (directory == NULL || directory[0] == '\0') return;
    int length = snprintf(trigger, sizeof trigger, "%s/%s", directory, program_invocation_short_name);
    if (length < 0 || (size_t)length >= sizeof trigger) trigger[0] = '\0';
}

// Whether the test asked for a loss since the last one, which this answers.
static bool requested(void) {
    pthread_once(&trigger_once, find_trigger);
    return trigger[0] != '\0' && unlink(trigger) == 0;
}

// Whether `device` is lost, losing it first when the test asked. The work
// submitted before the loss finishes first, so nothing the program frees
// once it hears of the loss is still in use: on a device the driver lost,
// nothing runs either. The caller holds `queue`, the device's only queue a
// program of this repository submits to.
static bool lost(Device *device, VkQueue queue) {
    if (atomic_load(&device->lost)) return true;
    if (!requested()) return false;
    device->queueWaitIdle(queue);
    atomic_store(&device->lost, true);
    fprintf(stderr, "%s: %s lost a device as asked\n", VULKAN_DEVICE_LOSS_LAYER_NAME,
            program_invocation_short_name);
    return true;
}

// MARK: - Imports the test refuses

static pthread_once_t refusal_once = PTHREAD_ONCE_INIT;
static char refusal[PATH_MAX];

static void find_refusal(void) {
    const char *directory = getenv(VULKAN_DEVICE_LOSS_DIRECTORY_VARIABLE);
    if (directory == NULL || directory[0] == '\0') return;
    int length = snprintf(refusal, sizeof refusal, "%s/%s%s", directory,
                          program_invocation_short_name, VULKAN_DEVICE_LOSS_REFUSAL_SUFFIX);
    if (length < 0 || (size_t)length >= sizeof refusal) refusal[0] = '\0';
}

// Whether the test refuses to let the program import the DMA-BUF of the
// image `info` describes: while its request names the image's width and
// height, as "640x480".
static bool refuses(const VkImageCreateInfo *info) {
    bool dmabuf = false;
    for (const VkBaseInStructure *next = info->pNext; next != NULL; next = next->pNext) {
        if (next->sType != VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO) continue;
        VkExternalMemoryHandleTypeFlags types =
            ((const VkExternalMemoryImageCreateInfo *)next)->handleTypes;
        dmabuf = (types & VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT) != 0;
    }
    if (!dmabuf) return false;
    pthread_once(&refusal_once, find_refusal);
    if (refusal[0] == '\0') return false;
    FILE *request = fopen(refusal, "re");
    if (request == NULL) return false;
    unsigned width = 0, height = 0;
    bool named = fscanf(request, "%ux%u", &width, &height) == 2;
    fclose(request);
    return named && width == info->extent.width && height == info->extent.height;
}

// The images the layer refuses memory to, each of the device it names.
typedef struct {
    void *device;
    VkImage image;
} RefusedImage;

static RefusedImage refused[capacity];

static VKAPI_ATTR VkResult VKAPI_CALL layer_CreateImage(
    VkDevice handle, const VkImageCreateInfo *info, const VkAllocationCallbacks *allocator,
    VkImage *image) {
    Device *device = device_of(handle);
    VkResult result = device->createImage(handle, info, allocator, image);
    if (result != VK_SUCCESS || !refuses(info)) return result;
    bool recorded = false;
    pthread_mutex_lock(&lock);
    for (int index = 0; index < capacity && !recorded; index++) {
        if (refused[index].device != NULL) continue;
        refused[index] = (RefusedImage){.device = key(handle), .image = *image};
        recorded = true;
    }
    pthread_mutex_unlock(&lock);
    if (!recorded) {
        device->destroyImage(handle, *image, allocator);
        *image = VK_NULL_HANDLE;
        return VK_ERROR_OUT_OF_HOST_MEMORY;
    }
    return VK_SUCCESS;
}

// Whether `image` of the device `handle` keys is one the layer refuses,
// forgetting it when `forget` is set.
static bool is_refused(VkDevice handle, VkImage image, bool forget) {
    bool found = false;
    pthread_mutex_lock(&lock);
    for (int index = 0; index < capacity && !found; index++) {
        if (refused[index].device != key(handle) || refused[index].image != image) continue;
        found = true;
        if (forget) refused[index] = (RefusedImage){0};
    }
    pthread_mutex_unlock(&lock);
    return found;
}

static VKAPI_ATTR void VKAPI_CALL layer_DestroyImage(
    VkDevice handle, VkImage image, const VkAllocationCallbacks *allocator) {
    Device *device = device_of(handle);
    if (image != VK_NULL_HANDLE) is_refused(handle, image, true);
    device->destroyImage(handle, image, allocator);
}

// The import of a refused image's DMA-BUF fails as a driver's does that
// cannot take the buffer, and leaves the descriptor with the program.
static VKAPI_ATTR VkResult VKAPI_CALL layer_AllocateMemory(
    VkDevice handle, const VkMemoryAllocateInfo *info, const VkAllocationCallbacks *allocator,
    VkDeviceMemory *memory) {
    Device *device = device_of(handle);
    bool imports = false;
    VkImage image = VK_NULL_HANDLE;
    for (const VkBaseInStructure *next = info->pNext; next != NULL; next = next->pNext) {
        if (next->sType == VK_STRUCTURE_TYPE_IMPORT_MEMORY_FD_INFO_KHR) {
            imports = ((const VkImportMemoryFdInfoKHR *)next)->handleType ==
                      VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT;
        } else if (next->sType == VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO) {
            image = ((const VkMemoryDedicatedAllocateInfo *)next)->image;
        }
    }
    if (imports && image != VK_NULL_HANDLE && is_refused(handle, image, false)) {
        fprintf(stderr, "%s: %s refused an import as asked\n", VULKAN_DEVICE_LOSS_LAYER_NAME,
                program_invocation_short_name);
        return VK_ERROR_INVALID_EXTERNAL_HANDLE;
    }
    return device->allocateMemory(handle, info, allocator, memory);
}

// MARK: - Work the test stops

typedef enum {
    /// The device runs and reports its work.
    stall_none,
    /// A submission never returned, as a driver's that hangs.
    stall_submission,
    /// The device still runs what it is given, but reports nothing
    /// finished, as a driver that lost track of its queue.
    stall_completion,
} Stall;

static pthread_once_t stall_once = PTHREAD_ONCE_INIT;
static char stall_request[PATH_MAX];

static void find_stall(void) {
    const char *directory = getenv(VULKAN_DEVICE_LOSS_DIRECTORY_VARIABLE);
    if (directory == NULL || directory[0] == '\0') return;
    int length = snprintf(stall_request, sizeof stall_request, "%s/%s%s", directory,
                          program_invocation_short_name, VULKAN_DEVICE_LOSS_STALL_SUFFIX);
    if (length < 0 || (size_t)length >= sizeof stall_request) stall_request[0] = '\0';
}

// What the test asked to stop since its last request, which this answers.
static Stall requested_stall(void) {
    pthread_once(&stall_once, find_stall);
    if (stall_request[0] == '\0') return stall_none;
    FILE *request = fopen(stall_request, "re");
    if (request == NULL) return stall_none;
    char kind[16] = {0};
    bool named = fscanf(request, "%15s", kind) == 1;
    fclose(request);
    if (unlink(stall_request) != 0 || !named) return stall_none;
    if (strcmp(kind, "submission") == 0) return stall_submission;
    if (strcmp(kind, "completion") == 0) return stall_completion;
    return stall_none;
}

// The calling thread never comes back, as from a driver call that hangs.
_Noreturn static void hang(void) {
    for (;;) sleep(3600);
}

// Stop `device` as the test asked, from the submission that finds the
// request on. A stopped submission never returns; otherwise the work goes
// to the driver.
static void stop_if_asked(Device *device) {
    if (atomic_load(&device->stall) == stall_none) {
        Stall asked = requested_stall();
        int expected = stall_none;
        if (asked != stall_none && atomic_compare_exchange_strong(&device->stall, &expected, asked)) {
            fprintf(stderr, "%s: %s %s as asked\n", VULKAN_DEVICE_LOSS_LAYER_NAME,
                    program_invocation_short_name,
                    asked == stall_submission ? "stopped a submission"
                                              : "stopped reporting finished work");
        }
    }
    if (atomic_load(&device->stall) == stall_submission) hang();
}

// Whether `device` reports none of its work finished.
static bool hides_completion(Device *device) {
    return atomic_load(&device->stall) == stall_completion;
}

// A wait for work that never finishes returns once its timeout passed, or
// never.
static VkResult time_out(uint64_t timeout) {
    if (timeout == UINT64_MAX) hang();
    struct timespec left = {.tv_sec = (time_t)(timeout / 1000000000),
                            .tv_nsec = (long)(timeout % 1000000000)};
    while (nanosleep(&left, &left) != 0 && errno == EINTR) {
    }
    return VK_TIMEOUT;
}

// The value each timeline semaphore of a device that hides its completions
// had when the program first read it afterwards, which it keeps.
typedef struct {
    void *device;
    VkSemaphore semaphore;
    uint64_t value;
} HeldCounter;

static HeldCounter held_counters[capacity * 4];

static VkResult held_counter(VkDevice handle, VkSemaphore semaphore, uint64_t *value,
                             PFN_vkGetSemaphoreCounterValue read) {
    enum { count = sizeof held_counters / sizeof held_counters[0] };
    bool found = false;
    pthread_mutex_lock(&lock);
    for (int index = 0; index < count && !found; index++) {
        if (held_counters[index].device != key(handle) ||
            held_counters[index].semaphore != semaphore) {
            continue;
        }
        *value = held_counters[index].value;
        found = true;
    }
    pthread_mutex_unlock(&lock);
    if (found) return VK_SUCCESS;
    VkResult result = read(handle, semaphore, value);
    if (result != VK_SUCCESS) return result;
    pthread_mutex_lock(&lock);
    for (int index = 0; index < count; index++) {
        if (held_counters[index].device != NULL) continue;
        held_counters[index] = (HeldCounter){key(handle), semaphore, *value};
        break;
    }
    pthread_mutex_unlock(&lock);
    return VK_SUCCESS;
}

// MARK: - Submissions and waits

static VKAPI_ATTR VkResult VKAPI_CALL layer_QueueSubmit(
    VkQueue queue, uint32_t count, const VkSubmitInfo *submits, VkFence fence) {
    Device *device = device_of(queue);
    if (lost(device, queue)) return VK_ERROR_DEVICE_LOST;
    stop_if_asked(device);
    return device->queueSubmit(queue, count, submits, fence);
}

static VKAPI_ATTR VkResult VKAPI_CALL layer_QueueSubmit2(
    VkQueue queue, uint32_t count, const VkSubmitInfo2 *submits, VkFence fence) {
    Device *device = device_of(queue);
    if (lost(device, queue)) return VK_ERROR_DEVICE_LOST;
    stop_if_asked(device);
    return device->queueSubmit2(queue, count, submits, fence);
}

static VKAPI_ATTR VkResult VKAPI_CALL layer_QueueSubmit2KHR(
    VkQueue queue, uint32_t count, const VkSubmitInfo2 *submits, VkFence fence) {
    Device *device = device_of(queue);
    if (lost(device, queue)) return VK_ERROR_DEVICE_LOST;
    stop_if_asked(device);
    return device->queueSubmit2KHR(queue, count, submits, fence);
}

static VKAPI_ATTR VkResult VKAPI_CALL layer_QueueBindSparse(
    VkQueue queue, uint32_t count, const VkBindSparseInfo *binds, VkFence fence) {
    Device *device = device_of(queue);
    if (lost(device, queue)) return VK_ERROR_DEVICE_LOST;
    stop_if_asked(device);
    return device->queueBindSparse(queue, count, binds, fence);
}

// The waits for a whole queue or device still wait, so they return only
// once nothing runs: on a stopped device, never.
static VKAPI_ATTR VkResult VKAPI_CALL layer_QueueWaitIdle(VkQueue queue) {
    Device *device = device_of(queue);
    if (atomic_load(&device->stall) != stall_none) hang();
    VkResult result = device->queueWaitIdle(queue);
    return atomic_load(&device->lost) ? VK_ERROR_DEVICE_LOST : result;
}

static VKAPI_ATTR VkResult VKAPI_CALL layer_DeviceWaitIdle(VkDevice handle) {
    Device *device = device_of(handle);
    if (atomic_load(&device->stall) != stall_none) hang();
    VkResult result = device->deviceWaitIdle(handle);
    return atomic_load(&device->lost) ? VK_ERROR_DEVICE_LOST : result;
}

// A fence or semaphore of a lost device never signals, so its waits return
// at once. One of a device that hides its completions never signals
// either, and its waits run out their time.
static VKAPI_ATTR VkResult VKAPI_CALL layer_WaitForFences(
    VkDevice handle, uint32_t count, const VkFence *fences, VkBool32 all, uint64_t timeout) {
    Device *device = device_of(handle);
    if (atomic_load(&device->lost)) return VK_ERROR_DEVICE_LOST;
    if (hides_completion(device)) return time_out(timeout);
    return device->waitForFences(handle, count, fences, all, timeout);
}

static VKAPI_ATTR VkResult VKAPI_CALL layer_GetFenceStatus(VkDevice handle, VkFence fence) {
    Device *device = device_of(handle);
    if (atomic_load(&device->lost)) return VK_ERROR_DEVICE_LOST;
    if (hides_completion(device)) return VK_NOT_READY;
    return device->getFenceStatus(handle, fence);
}

static VKAPI_ATTR VkResult VKAPI_CALL layer_WaitSemaphores(
    VkDevice handle, const VkSemaphoreWaitInfo *info, uint64_t timeout) {
    Device *device = device_of(handle);
    if (atomic_load(&device->lost)) return VK_ERROR_DEVICE_LOST;
    if (hides_completion(device)) return time_out(timeout);
    return device->waitSemaphores(handle, info, timeout);
}

static VKAPI_ATTR VkResult VKAPI_CALL layer_WaitSemaphoresKHR(
    VkDevice handle, const VkSemaphoreWaitInfo *info, uint64_t timeout) {
    Device *device = device_of(handle);
    if (atomic_load(&device->lost)) return VK_ERROR_DEVICE_LOST;
    if (hides_completion(device)) return time_out(timeout);
    return device->waitSemaphoresKHR(handle, info, timeout);
}

static VKAPI_ATTR VkResult VKAPI_CALL layer_GetSemaphoreCounterValue(
    VkDevice handle, VkSemaphore semaphore, uint64_t *value) {
    Device *device = device_of(handle);
    if (atomic_load(&device->lost)) return VK_ERROR_DEVICE_LOST;
    if (hides_completion(device)) {
        return held_counter(handle, semaphore, value, device->getSemaphoreCounterValue);
    }
    return device->getSemaphoreCounterValue(handle, semaphore, value);
}

static VKAPI_ATTR VkResult VKAPI_CALL layer_GetSemaphoreCounterValueKHR(
    VkDevice handle, VkSemaphore semaphore, uint64_t *value) {
    Device *device = device_of(handle);
    if (atomic_load(&device->lost)) return VK_ERROR_DEVICE_LOST;
    if (hides_completion(device)) {
        return held_counter(handle, semaphore, value, device->getSemaphoreCounterValueKHR);
    }
    return device->getSemaphoreCounterValueKHR(handle, semaphore, value);
}

// MARK: - Devices

static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL layer_GetDeviceProcAddr(VkDevice, const char *);

static VKAPI_ATTR void VKAPI_CALL layer_DestroyDevice(
    VkDevice handle, const VkAllocationCallbacks *allocator) {
    if (handle == VK_NULL_HANDLE) return;
    Device *device = device_of(handle);
    PFN_vkDestroyDevice destroy = device->destroy;
    pthread_mutex_lock(&lock);
    device->key = NULL;
    pthread_mutex_unlock(&lock);
    destroy(handle, allocator);
}

static PFN_vkVoidFunction own_device_function(const char *name) {
    static const struct {
        const char *name;
        PFN_vkVoidFunction function;
    } functions[] = {
        {"vkGetDeviceProcAddr", (PFN_vkVoidFunction)layer_GetDeviceProcAddr},
        {"vkDestroyDevice", (PFN_vkVoidFunction)layer_DestroyDevice},
        {"vkQueueSubmit", (PFN_vkVoidFunction)layer_QueueSubmit},
        {"vkQueueSubmit2", (PFN_vkVoidFunction)layer_QueueSubmit2},
        {"vkQueueSubmit2KHR", (PFN_vkVoidFunction)layer_QueueSubmit2KHR},
        {"vkQueueBindSparse", (PFN_vkVoidFunction)layer_QueueBindSparse},
        {"vkQueueWaitIdle", (PFN_vkVoidFunction)layer_QueueWaitIdle},
        {"vkDeviceWaitIdle", (PFN_vkVoidFunction)layer_DeviceWaitIdle},
        {"vkWaitForFences", (PFN_vkVoidFunction)layer_WaitForFences},
        {"vkGetFenceStatus", (PFN_vkVoidFunction)layer_GetFenceStatus},
        {"vkWaitSemaphores", (PFN_vkVoidFunction)layer_WaitSemaphores},
        {"vkWaitSemaphoresKHR", (PFN_vkVoidFunction)layer_WaitSemaphoresKHR},
        {"vkGetSemaphoreCounterValue", (PFN_vkVoidFunction)layer_GetSemaphoreCounterValue},
        {"vkGetSemaphoreCounterValueKHR", (PFN_vkVoidFunction)layer_GetSemaphoreCounterValueKHR},
        {"vkCreateImage", (PFN_vkVoidFunction)layer_CreateImage},
        {"vkDestroyImage", (PFN_vkVoidFunction)layer_DestroyImage},
        {"vkAllocateMemory", (PFN_vkVoidFunction)layer_AllocateMemory},
    };
    for (size_t index = 0; index < sizeof functions / sizeof functions[0]; index++) {
        if (strcmp(name, functions[index].name) == 0) return functions[index].function;
    }
    return NULL;
}

// A command the device below does not offer, such as one of an extension
// the program did not enable, the layer does not offer either.
static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL layer_GetDeviceProcAddr(
    VkDevice handle, const char *name) {
    Device *device = device_of(handle);
    PFN_vkVoidFunction next = device->next(handle, name);
    if (next == NULL) return NULL;
    PFN_vkVoidFunction own = own_device_function(name);
    return own != NULL ? own : next;
}

static VKAPI_ATTR VkResult VKAPI_CALL layer_CreateDevice(
    VkPhysicalDevice physicalDevice, const VkDeviceCreateInfo *info,
    const VkAllocationCallbacks *allocator, VkDevice *handle) {
    VkLayerDeviceCreateInfo *link = (VkLayerDeviceCreateInfo *)info->pNext;
    while (link != NULL && !(link->sType == VK_STRUCTURE_TYPE_LOADER_DEVICE_CREATE_INFO &&
                             link->function == VK_LAYER_LINK_INFO)) {
        link = (VkLayerDeviceCreateInfo *)link->pNext;
    }
    if (link == NULL) return VK_ERROR_INITIALIZATION_FAILED;
    PFN_vkGetInstanceProcAddr nextInstance = link->u.pLayerInfo->pfnNextGetInstanceProcAddr;
    PFN_vkGetDeviceProcAddr next = link->u.pLayerInfo->pfnNextGetDeviceProcAddr;
    link->u.pLayerInfo = link->u.pLayerInfo->pNext;
    Instance *owner = find_instance(key(physicalDevice));
    PFN_vkCreateDevice create = (PFN_vkCreateDevice)nextInstance(
        owner != NULL ? owner->instance : VK_NULL_HANDLE, "vkCreateDevice");
    if (create == NULL) return VK_ERROR_INITIALIZATION_FAILED;
    VkResult result = create(physicalDevice, info, allocator, handle);
    if (result != VK_SUCCESS) return result;

    Device device = {.key = key(*handle), .next = next};
    device.destroy = (PFN_vkDestroyDevice)next(*handle, "vkDestroyDevice");
    device.queueSubmit = (PFN_vkQueueSubmit)next(*handle, "vkQueueSubmit");
    device.queueSubmit2 = (PFN_vkQueueSubmit2)next(*handle, "vkQueueSubmit2");
    device.queueSubmit2KHR = (PFN_vkQueueSubmit2)next(*handle, "vkQueueSubmit2KHR");
    device.queueBindSparse = (PFN_vkQueueBindSparse)next(*handle, "vkQueueBindSparse");
    device.queueWaitIdle = (PFN_vkQueueWaitIdle)next(*handle, "vkQueueWaitIdle");
    device.deviceWaitIdle = (PFN_vkDeviceWaitIdle)next(*handle, "vkDeviceWaitIdle");
    device.waitForFences = (PFN_vkWaitForFences)next(*handle, "vkWaitForFences");
    device.getFenceStatus = (PFN_vkGetFenceStatus)next(*handle, "vkGetFenceStatus");
    device.waitSemaphores = (PFN_vkWaitSemaphores)next(*handle, "vkWaitSemaphores");
    device.waitSemaphoresKHR = (PFN_vkWaitSemaphores)next(*handle, "vkWaitSemaphoresKHR");
    device.getSemaphoreCounterValue =
        (PFN_vkGetSemaphoreCounterValue)next(*handle, "vkGetSemaphoreCounterValue");
    device.getSemaphoreCounterValueKHR =
        (PFN_vkGetSemaphoreCounterValue)next(*handle, "vkGetSemaphoreCounterValueKHR");
    device.createImage = (PFN_vkCreateImage)next(*handle, "vkCreateImage");
    device.destroyImage = (PFN_vkDestroyImage)next(*handle, "vkDestroyImage");
    device.allocateMemory = (PFN_vkAllocateMemory)next(*handle, "vkAllocateMemory");
    bool recorded = false;
    pthread_mutex_lock(&lock);
    for (int index = 0; index < capacity && !recorded; index++) {
        if (devices[index].key != NULL) continue;
        devices[index] = device;
        atomic_init(&devices[index].lost, false);
        atomic_init(&devices[index].stall, stall_none);
        recorded = true;
    }
    pthread_mutex_unlock(&lock);
    if (!recorded) {
        device.destroy(*handle, allocator);
        *handle = VK_NULL_HANDLE;
        return VK_ERROR_OUT_OF_HOST_MEMORY;
    }
    return VK_SUCCESS;
}

// MARK: - Instances

static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL layer_GetInstanceProcAddr(VkInstance, const char *);

static VKAPI_ATTR VkResult VKAPI_CALL layer_CreateInstance(
    const VkInstanceCreateInfo *info, const VkAllocationCallbacks *allocator, VkInstance *handle) {
    VkLayerInstanceCreateInfo *link = (VkLayerInstanceCreateInfo *)info->pNext;
    while (link != NULL && !(link->sType == VK_STRUCTURE_TYPE_LOADER_INSTANCE_CREATE_INFO &&
                             link->function == VK_LAYER_LINK_INFO)) {
        link = (VkLayerInstanceCreateInfo *)link->pNext;
    }
    if (link == NULL) return VK_ERROR_INITIALIZATION_FAILED;
    PFN_vkGetInstanceProcAddr next = link->u.pLayerInfo->pfnNextGetInstanceProcAddr;
    link->u.pLayerInfo = link->u.pLayerInfo->pNext;
    PFN_vkCreateInstance create = (PFN_vkCreateInstance)next(VK_NULL_HANDLE, "vkCreateInstance");
    if (create == NULL) return VK_ERROR_INITIALIZATION_FAILED;
    VkResult result = create(info, allocator, handle);
    if (result != VK_SUCCESS) return result;

    Instance instance = {
        .key = key(*handle),
        .instance = *handle,
        .next = next,
        .destroy = (PFN_vkDestroyInstance)next(*handle, "vkDestroyInstance"),
    };
    bool recorded = false;
    pthread_mutex_lock(&lock);
    for (int index = 0; index < capacity && !recorded; index++) {
        if (instances[index].key != NULL) continue;
        instances[index] = instance;
        recorded = true;
    }
    pthread_mutex_unlock(&lock);
    if (!recorded) {
        instance.destroy(*handle, allocator);
        *handle = VK_NULL_HANDLE;
        return VK_ERROR_OUT_OF_HOST_MEMORY;
    }
    return VK_SUCCESS;
}

static VKAPI_ATTR void VKAPI_CALL layer_DestroyInstance(
    VkInstance handle, const VkAllocationCallbacks *allocator) {
    if (handle == VK_NULL_HANDLE) return;
    Instance *instance = find_instance(key(handle));
    if (instance == NULL) return;
    PFN_vkDestroyInstance destroy = instance->destroy;
    pthread_mutex_lock(&lock);
    instance->key = NULL;
    pthread_mutex_unlock(&lock);
    destroy(handle, allocator);
}

static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL layer_GetInstanceProcAddr(
    VkInstance handle, const char *name) {
    if (strcmp(name, "vkGetInstanceProcAddr") == 0) {
        return (PFN_vkVoidFunction)layer_GetInstanceProcAddr;
    }
    if (strcmp(name, "vkCreateInstance") == 0) return (PFN_vkVoidFunction)layer_CreateInstance;
    if (strcmp(name, "vkDestroyInstance") == 0) return (PFN_vkVoidFunction)layer_DestroyInstance;
    if (strcmp(name, "vkCreateDevice") == 0) return (PFN_vkVoidFunction)layer_CreateDevice;
    if (strcmp(name, "vkGetDeviceProcAddr") == 0) {
        return (PFN_vkVoidFunction)layer_GetDeviceProcAddr;
    }
    if (handle == VK_NULL_HANDLE) return NULL;
    Instance *instance = find_instance(key(handle));
    return instance != NULL ? instance->next(handle, name) : NULL;
}

// MARK: - Loading

VKAPI_ATTR VkResult VKAPI_CALL vkNegotiateLoaderLayerInterfaceVersion(
    VkNegotiateLayerInterface *interface) {
    if (interface == NULL || interface->sType != LAYER_NEGOTIATE_INTERFACE_STRUCT ||
        interface->loaderLayerInterfaceVersion < 2) {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    interface->loaderLayerInterfaceVersion = 2;
    interface->pfnGetInstanceProcAddr = layer_GetInstanceProcAddr;
    interface->pfnGetDeviceProcAddr = layer_GetDeviceProcAddr;
    interface->pfnGetPhysicalDeviceProcAddr = NULL;
    return VK_SUCCESS;
}

static const char marker = 0;

const char *vulkan_device_loss_layer_library(void) {
    Dl_info info;
    if (dladdr(&marker, &info) == 0) return NULL;
    return info.dli_fname;
}
