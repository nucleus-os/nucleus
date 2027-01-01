package linuxsdk

import (
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdklayout"
)

// processorSource is the processor check in C. The linker script asks for
// it by name, so every program carries it. Skia's objects also carry the
// mark that has the loader refuse a program, which the GNU linkers copy
// into it and LLD, the static Swift runtime's linker, drops.
//
// It runs before the program's other initializers, and compiles for any
// x86-64 processor, as nothing else in the archive does.
const processorSource = `#include <unistd.h>

__attribute__((constructor(101))) void ` + sdklayout.ProcessorCheck + `(void) {
    static const char message[] =
        "This program needs an ` + linuxroot.Processor + ` processor.\n";
    __builtin_cpu_init();
    if (__builtin_cpu_supports("` + linuxroot.Processor + `")) return;
    (void)!write(STDERR_FILENO, message, sizeof message - 1);
    _exit(1);
}
`
