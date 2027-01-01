#include <emscripten.h>
#include <stddef.h>

// Count calls from linked clients. This excludes allocator internals,
// JavaScript, the browser and GPU storage.
static thread_local unsigned requests;

extern "C" {
void *__real_malloc(size_t);
void *__real_calloc(size_t, size_t);
void *__real_realloc(void *, size_t);

void *__wrap_malloc(size_t bytes) {
    ++requests;
    return __real_malloc(bytes);
}

void *__wrap_calloc(size_t count, size_t bytes) {
    ++requests;
    return __real_calloc(count, bytes);
}

void *__wrap_realloc(void *previous, size_t bytes) {
    ++requests;
    return __real_realloc(previous, bytes);
}

EMSCRIPTEN_KEEPALIVE unsigned allocationRequests() { return requests; }
}
