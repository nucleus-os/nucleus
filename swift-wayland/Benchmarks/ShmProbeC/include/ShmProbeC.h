#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct shm_stamp {
    int64_t elapsed_ns, cpu_ns, faults;
    int cpu;
};

struct shm_stamp shm_now(void);
int shm_allowed(int cpu);
int shm_pin(int cpu);
int64_t shm_arena_bytes(void);
int64_t shm_mapped_bytes(void);

#ifdef __cplusplus
}
#endif
