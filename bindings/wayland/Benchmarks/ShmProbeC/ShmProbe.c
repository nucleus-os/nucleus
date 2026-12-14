#define _GNU_SOURCE
#include "ShmProbeC.h"

#include <malloc.h>
#include <sched.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <time.h>

static int64_t now(clockid_t clock) {
    struct timespec t;
    if (clock_gettime(clock, &t) != 0) abort();
    return t.tv_sec * 1000000000LL + t.tv_nsec;
}

struct shm_stamp shm_now(void) {
    struct rusage usage;
    int cpu = sched_getcpu();
    if (cpu < 0 || getrusage(RUSAGE_THREAD, &usage) != 0) abort();
    return (struct shm_stamp){now(CLOCK_MONOTONIC), now(CLOCK_THREAD_CPUTIME_ID),
                              usage.ru_minflt, cpu};
}

int shm_allowed(int cpu) {
    cpu_set_t mask;
    if (sched_getaffinity(0, sizeof(mask), &mask) != 0) abort();
    return CPU_ISSET(cpu, &mask);
}

int shm_pin(int cpu) {
    cpu_set_t mask;
    CPU_ZERO(&mask);
    CPU_SET(cpu, &mask);
    return sched_setaffinity(0, sizeof(mask), &mask);
}

int64_t shm_arena_bytes(void) { return mallinfo2().arena; }
int64_t shm_mapped_bytes(void) { return mallinfo2().hblkhd; }
