// The layout replay preloads this file as a standalone library. The
// publication probe links it directly. Neither ranked build interposes.
#if defined(LAYOUT_MEMORY) || defined(PUBLICATION_PHASES)
#include <inttypes.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>

static _Atomic uint64_t calls;

#ifdef PUBLICATION_PHASES
uint64_t bitmeadow_benchmark_allocation_count(void) {
    return atomic_load_explicit(&calls, memory_order_relaxed);
}
#endif

#ifdef __APPLE__
#include <dlfcn.h>
#include <malloc/malloc.h>

static void record(uint32_t type, uintptr_t a, uintptr_t b, uintptr_t c, uintptr_t result, uint32_t skip) {
    if (type & 2) atomic_fetch_add_explicit(&calls, 1, memory_order_relaxed);
}

static void start(void) {
    // libmalloc owns this slot. A competing observer would invalidate the run.
    __typeof__(&record)* logger = dlsym(RTLD_DEFAULT, "malloc_logger");
    if (!logger || *logger) abort();
    *logger = record;
}

static uint64_t heap_bytes(void) {
    malloc_statistics_t stats;
    malloc_zone_statistics(NULL, &stats);
    return stats.size_in_use;
}

#define RSS_UNIT 1
#else
#include <malloc.h>

// The Linux role pins glibc. Forward directly to its allocator to avoid
// recursion during symbol resolution. Count allocation requests, including
// reallocations. Private calls inside libc can bypass these entry points.
extern void *__libc_malloc(size_t);
extern void *__libc_calloc(size_t, size_t);
extern void *__libc_realloc(void *, size_t);
extern void *__libc_memalign(size_t, size_t);

void *malloc(size_t size) {
    atomic_fetch_add_explicit(&calls, 1, memory_order_relaxed);
    return __libc_malloc(size);
}
void *calloc(size_t n, size_t size) {
    atomic_fetch_add_explicit(&calls, 1, memory_order_relaxed);
    return __libc_calloc(n, size);
}
void *realloc(void *ptr, size_t size) {
    if (size) atomic_fetch_add_explicit(&calls, 1, memory_order_relaxed);
    return __libc_realloc(ptr, size);
}
void *aligned_alloc(size_t alignment, size_t size) {
    atomic_fetch_add_explicit(&calls, 1, memory_order_relaxed);
    return __libc_memalign(alignment, size);
}
#include <errno.h>
int posix_memalign(void **result, size_t alignment, size_t size) {
    if (alignment < sizeof(void *) || (alignment & (alignment - 1))) return EINVAL;
    int saved = errno;
    void *p = aligned_alloc(alignment, size);
    errno = saved;
    if (!p) return ENOMEM;
    *result = p;
    return 0;
}

#ifdef LAYOUT_MEMORY
static void start(void) {}

static uint64_t heap_bytes(void) {
    struct mallinfo2 stats = mallinfo2();
    return stats.uordblks + stats.hblkhd;
}

#define RSS_UNIT 1024
#endif
#endif

#ifdef LAYOUT_MEMORY
// Drivers call once before mounting, after every edit, and once to flush.
// Preallocate the output buffer and exclude the observation from the count.
void layout_checkpoint(int64_t measurements) {
    static FILE *output;
    static char buffer[65536];
    if (measurements == -2) {
        if (fclose(output)) abort();
        return;
    }
    if (measurements == -1) {
        output = fopen(getenv("LAYOUT_MEMORY_PATH"), "w");
        if (!output || setvbuf(output, buffer, _IOFBF, sizeof(buffer))) abort();
        start();
        measurements = 0;
        atomic_store(&calls, 0);
    }
    uint64_t allocations = atomic_load(&calls);
    struct rusage usage;
    if (getrusage(RUSAGE_SELF, &usage)) abort();
    if (fprintf(output, "%" PRIu64 " %" PRId64 " %" PRIu64 " %" PRIu64 "\n",
                allocations, measurements, heap_bytes(), (uint64_t)usage.ru_maxrss * RSS_UNIT) < 0) abort();
    atomic_store(&calls, 0);
}
#endif
#endif
