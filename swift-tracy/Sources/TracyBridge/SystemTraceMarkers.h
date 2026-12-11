#pragma once

#include <stddef.h>
#include <stdint.h>

// Atrace-format markers written to the kernel's trace_marker, which a system
// trace (Perfetto's traced_probes, or trace-cmd) records beside the kernel's
// own events on the same clock. NUCLEUS_TRACE_MARKERS=1 in the environment
// turns them on for the process's life; without it every call returns after
// one load.
namespace swift_tracy_markers {

bool enabled();
void begin(const char *name, size_t nameLength);
void end();
void counter(const char *name, double value);
void counter(const char *name, int64_t value);
void instant(const char *text, size_t textLength);
void asyncBegin(const char *name);
void asyncEnd(const char *name);

} // namespace swift_tracy_markers
