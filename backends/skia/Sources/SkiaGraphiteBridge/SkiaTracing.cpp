// Skia's own trace points, forwarded into Bitmeadow's trace bridge.
//
// Skia marks its work, Graphite's snap, resource preparation, pipeline
// lookups, and path rasterization among it, with TRACE_EVENT scopes that an
// SkEventTracer receives. When the process traces (Tracy compiled in, or
// system-trace markers on), the tracer turns each scope into a bridge zone,
// which reaches Tracy and the system trace's atrace markers alike, so a
// frame's time inside Skia is attributed to Skia's own phases. Otherwise no
// tracer is installed and each trace point costs one load of a flag Skia
// keeps.

#include "include/utils/SkEventTracer.h"

#include <TracyBridge/TraceBridge.h>

#include <cstdio>
#include <cstring>
#include <vector>

namespace {

// Skia caches the flag pointer per call site and reads it at every trace
// point. Every category records: Graphite files its work under
// "disabled-by-default-skia.gpu", and a process traces only when asked to.
const uint8_t recording = SkEventTracer::kEnabledForRecording_CategoryGroupEnabledFlags;

constexpr char phaseComplete = 'X';
constexpr char phaseInstant = 'I';
constexpr char phaseInstantLegacy = 'i';

class BridgeEventTracer final : public SkEventTracer {
public:
  const uint8_t *getCategoryGroupEnabled(const char *) override { return &recording; }

  const char *getCategoryGroupName(const uint8_t *) override { return "skia"; }

  // A scoped event begins here and ends in updateTraceEventDuration on the
  // same thread, in strict nesting, so a thread's open zones are a stack.
  Handle addTraceEvent(
      char phase, const uint8_t *, const char *name, uint64_t, int32_t, const char **,
      const uint8_t *, const uint64_t *, uint8_t) override {
    const size_t length = std::strlen(name);
    if (phase == phaseComplete) {
      open().push_back(swift_tracy_begin_zone(name, length, "", 0, "", 0, 0, 0));
    } else if (phase == phaseInstant || phase == phaseInstantLegacy) {
      swift_tracy_message(name, length);
    }
    return 0;
  }

  void updateTraceEventDuration(const uint8_t *, const char *, Handle) override {
    auto &zones = open();
    if (zones.empty()) return;
    swift_tracy_end_zone(zones.back());
    zones.pop_back();
  }

private:
  static std::vector<SwiftTracyZoneContext> &open() {
    thread_local std::vector<SwiftTracyZoneContext> zones;
    return zones;
  }
};

} // namespace

// Installs the forwarder as the Skia unit loads, when the process traces.
// Skia accepts a tracer only before its first trace point asks for one, and
// any Skia call, text shaping among them, can come before the first Graphite
// context.
[[gnu::constructor]] static void installSkiaTracing() {
  if (!swift_tracy_enabled()) return;
  // Skia owns an installed tracer for the process's life.
  if (!SkEventTracer::SetInstance(new BridgeEventTracer())) {
    std::fputs("bitmeadow: Skia's trace points had a tracer already\n", stderr);
  }
}
