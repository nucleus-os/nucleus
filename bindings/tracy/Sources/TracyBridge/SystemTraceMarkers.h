#pragma once

#include <stddef.h>
#include <stdint.h>

// Atrace-format markers written to the kernel's trace_marker, which a system
// trace (Perfetto's traced_probes, or trace-cmd) records beside the kernel's
// own events on the same clock. BITMEADOW_TRACE_MARKERS=1 in the environment
// turns them on for the process's life; without it every call returns after
// one load.
namespace swift_tracy_markers {

bool enabled();
void begin(const char *name, size_t nameLength);
void end();
void counter(const char *name, int64_t value);
void instant(const char *text, size_t textLength);
void asyncBegin(const char *name);
void asyncEnd(const char *name);
// A finished interval on a named track of this process, spanning
// CLOCK_MONOTONIC nanoseconds start to end: work whose times are known only
// once it is over, such as the GPU's. Atrace has no timestamped event, so
// the marker is Bitmeadow's own, which Perfetto's trace processor ignores and
// Collider turns into a track event slice when it finishes the trace.
void interval(
    const char *track,
    size_t trackLength,
    const char *name,
    size_t nameLength,
    uint64_t start,
    uint64_t end);

} // namespace swift_tracy_markers
