#ifndef BENCHMARK_METRICS_C_H
#define BENCHMARK_METRICS_C_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct bitmeadow_benchmark_resource_snapshot {
    uint64_t heap_live_bytes;
    uint64_t allocator_mapped_bytes;
    uint64_t maximum_resident_bytes;
    uint64_t open_file_descriptors;
};

// Pin only the calling benchmark thread within its inherited CPU set.
int bitmeadow_benchmark_pin_thread(void);

// Linked only by the Linux publication diagnostic.
uint64_t bitmeadow_benchmark_allocation_count(void);

int bitmeadow_benchmark_capture_resources(
    struct bitmeadow_benchmark_resource_snapshot *snapshot);

#ifdef __cplusplus
}
#endif

#endif
