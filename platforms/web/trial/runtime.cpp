// Link experiment only. One errno cell for the unthreaded Swift runtime
// and musl. This browser fixture has no process arguments.
#include <stdint.h>
extern "C" {
int errno;
int *__errno_location() { return &errno; }
int *___errno_location() { return &errno; }
uint16_t __wasi_args_sizes_get(uint32_t *count, uint32_t *bytes) {
    *count = *bytes = 0;
    return 0;
}
uint16_t __wasi_args_get(char **, char *) { return 0; }
}
