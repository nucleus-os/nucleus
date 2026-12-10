#define _GNU_SOURCE
#include "NucleusRendererVulkanC.h"

#include <dlfcn.h>
#include <link.h>
#include <stddef.h>

static int keep_loaded(struct dl_phdr_info *info, size_t size, void *context) {
    (void)size;
    (void)context;
    // The main program has an empty name; everything else is a loaded
    // library, which RTLD_NOLOAD finds without loading anything new.
    if (info->dlpi_name != NULL && info->dlpi_name[0] != '\0') {
        (void)dlopen(info->dlpi_name, RTLD_NOW | RTLD_NOLOAD | RTLD_NODELETE);
    }
    return 0;
}

void nucleus_vulkan_keep_loaded_drivers(void) {
    (void)dl_iterate_phdr(keep_loaded, NULL);
}
