#include <TracyBridge/TraceBridge.h>

#include "SystemTraceMarkers.h"

extern "C" bool swift_tracy_system_enabled(void) {
  return swift_tracy_markers::enabled();
}

// Tracy's own switch (`-Xcc -DTRACY_ENABLE`) is the single toggle for the whole
// tracing stack. When it is set, the Tracy client translation unit
// compiles the instrumentation and defines the ___tracy_* symbols, so this
// bridge's calls must turn on to match. Enabling only one side would either
// reference undefined ___tracy_* symbols or link a client nothing calls, so
// TRACY_ENABLE implies SWIFT_TRACY_ENABLED here.
#if defined(TRACY_ENABLE) && !defined(SWIFT_TRACY_ENABLED)
#define SWIFT_TRACY_ENABLED 1
#endif

#if SWIFT_TRACY_ENABLED

#include <algorithm>
#include <cstring>
#include <deque>
#include <mutex>
#include <string>

struct ___tracy_c_zone_context {
  uint32_t id;
  int32_t active;
};

// Tracy's static source-location record. Layout matches Tracy's
// `___tracy_source_location_data` (we declare the C entry points by hand rather
// than pulling in TracyC.h). A `name` of nullptr means "no custom name".
struct ___tracy_source_location_data {
  const char *name;
  const char *function;
  const char *file;
  uint32_t line;
  uint32_t color;
};

// Static source locations are interned once and live for the process lifetime,
// so Tracy never frees them. This is deliberately NOT the allocated-srcloc API
// (`___tracy_alloc_srcloc*` / `___tracy_emit_zone_begin_alloc`): those return a
// single-use, Tracy-owned pointer freed after one `emit_zone_begin_alloc`, so
// caching and re-emitting one is a use-after-free + double-free.
extern "C" ___tracy_c_zone_context ___tracy_emit_zone_begin(
    const ___tracy_source_location_data *srcloc, int32_t active);
extern "C" void ___tracy_emit_zone_end(___tracy_c_zone_context ctx);
extern "C" void ___tracy_emit_zone_text(___tracy_c_zone_context ctx, const char *txt, size_t size);
extern "C" void ___tracy_emit_zone_value(___tracy_c_zone_context ctx, uint64_t value);
extern "C" void ___tracy_set_thread_name(const char *name);
// Tracy's message C API is severity-based: the old ___tracy_emit_message{,C}
// entry points were replaced by ___tracy_emit_logString(severity, color,
// callstack_depth, size, txt). Severity 2 is TracyMessageSeverityInfo.
constexpr int8_t kTracySeverityInfo = 2;
extern "C" void ___tracy_emit_logString(
    int8_t severity, int32_t color, int32_t callstack_depth, size_t size, const char *txt);
extern "C" void ___tracy_emit_plot(const char *name, double val);
extern "C" void ___tracy_emit_plot_int(const char *name, int64_t val);
extern "C" void ___tracy_emit_frame_mark_start(const char *name);
extern "C" void ___tracy_emit_frame_mark_end(const char *name);
extern "C" int32_t ___tracy_connected(void);
extern "C" void ___tracy_emit_frame_mark(const char *name);
// Tracy's GPU zone records, declared by hand like the CPU ones. The serial
// variants carry the data in submission order, which a backend that resolves
// timestamps after the frame provides.
struct ___tracy_gpu_time_data {
  int64_t gpuTime;
  uint16_t queryId;
  uint8_t context;
};
struct ___tracy_gpu_zone_begin_data {
  uint64_t srcloc;
  uint16_t queryId;
  uint8_t context;
};
struct ___tracy_gpu_zone_end_data {
  uint16_t queryId;
  uint8_t context;
};
struct ___tracy_gpu_new_context_data {
  int64_t gpuTime;
  float period;
  uint8_t context;
  uint8_t flags;
  uint8_t type;
};
struct ___tracy_gpu_context_name_data {
  uint8_t context;
  const char *name;
  uint16_t len;
};
extern "C" void ___tracy_emit_gpu_zone_begin_serial(const ___tracy_gpu_zone_begin_data);
extern "C" void ___tracy_emit_gpu_zone_end_serial(const ___tracy_gpu_zone_end_data);
extern "C" void ___tracy_emit_gpu_time_serial(const ___tracy_gpu_time_data);
extern "C" void ___tracy_emit_gpu_new_context_serial(const ___tracy_gpu_new_context_data);
extern "C" void ___tracy_emit_gpu_context_name_serial(const ___tracy_gpu_context_name_data);

namespace {

struct SourceLocationSlot final {
  std::string name;
  std::string function;
  std::string file;
  uint32_t line{0};
  uint32_t color{0};
  // Points at this slot's own persistent strings; valid for the slot's (i.e.
  // the process's) lifetime. `&loc` is handed to Tracy and must stay stable —
  // see the std::deque note below.
  ___tracy_source_location_data loc{};
};

std::mutex sourceLocationLock;
// std::deque, NOT std::vector: a static source location's address (`&slot.loc`)
// and its string pointers must never move once registered with Tracy. deque
// keeps existing elements at stable addresses across push_back; vector would
// reallocate and dangle every previously-registered srcloc.
std::deque<SourceLocationSlot> sourceLocationSlots;
std::mutex internedStringLock;
// std::deque for the same reason as sourceLocationSlots: internString hands
// Tracy a `c_str()` it must keep forever (plot names), and a std::vector
// reallocation would move the strings (dangling the small-string-optimized
// ones). deque keeps each interned string at a stable address.
std::deque<std::string> internedStrings;

std::string stringFromBytes(const char *bytes, size_t length)
{
  return bytes == nullptr || length == 0 ? std::string{} : std::string(bytes, length);
}

bool matches(
    const SourceLocationSlot &slot,
    const std::string &name,
    const std::string &function,
    const std::string &file,
    uint32_t line,
    uint32_t color)
{
  return slot.line == line &&
      slot.color == color &&
      slot.name == name &&
      slot.function == function &&
      slot.file == file;
}

const ___tracy_source_location_data *sourceLocation(
    const char *nameBytes,
    size_t nameLength,
    const char *functionBytes,
    size_t functionLength,
    const char *fileBytes,
    size_t fileLength,
    uint32_t line,
    uint32_t color)
{
  auto name = stringFromBytes(nameBytes, nameLength);
  auto function = stringFromBytes(functionBytes, functionLength);
  auto file = stringFromBytes(fileBytes, fileLength);

  std::scoped_lock lock(sourceLocationLock);
  for (const auto &slot : sourceLocationSlots) {
    if (matches(slot, name, function, file, line, color)) {
      return &slot.loc;
    }
  }

  auto &slot = sourceLocationSlots.emplace_back(SourceLocationSlot{
      .name = std::move(name),
      .function = std::move(function),
      .file = std::move(file),
      .line = line,
      .color = color,
  });
  // Build the static record only after the slot is at its final, stable deque
  // address, pointing at the slot's own persistent strings. A null name field
  // is Tracy's convention for "no custom name".
  slot.loc = ___tracy_source_location_data{
      .name = slot.name.empty() ? nullptr : slot.name.c_str(),
      .function = slot.function.c_str(),
      .file = slot.file.c_str(),
      .line = line,
      .color = color,
  };
  return &slot.loc;
}

const char *internString(const char *bytes, size_t length)
{
  auto value = stringFromBytes(bytes, length);
  std::scoped_lock lock(internedStringLock);
  for (const auto &candidate : internedStrings) {
    if (candidate == value) {
      return candidate.c_str();
    }
  }
  internedStrings.push_back(std::move(value));
  return internedStrings.back().c_str();
}

} // namespace

#endif

// Tracing is on when Tracy is compiled in or system trace markers are on.
extern "C" bool swift_tracy_enabled(void)
{
#if SWIFT_TRACY_ENABLED
  return true;
#else
  return swift_tracy_markers::enabled();
#endif
}

extern "C" bool swift_tracy_connected(void)
{
#if SWIFT_TRACY_ENABLED
  return ___tracy_connected() != 0;
#else
  return false;
#endif
}

extern "C" SwiftTracyZoneContext swift_tracy_begin_zone(
    const char *name,
    size_t nameLength,
    const char *function,
    size_t functionLength,
    const char *file,
    size_t fileLength,
    uint32_t line,
    uint32_t color)
{
  swift_tracy_markers::begin(name, nameLength);
#if SWIFT_TRACY_ENABLED
  const auto *loc = sourceLocation(
      name,
      nameLength,
      function,
      functionLength,
      file,
      fileLength,
      line,
      color);
  if (loc == nullptr) {
    return {};
  }
  const auto context = ___tracy_emit_zone_begin(loc, 1);
  return SwiftTracyZoneContext{context.id, context.active};
#else
  (void)name;
  (void)nameLength;
  (void)function;
  (void)functionLength;
  (void)file;
  (void)fileLength;
  (void)line;
  (void)color;
  return {};
#endif
}

extern "C" void swift_tracy_end_zone(SwiftTracyZoneContext zone)
{
  swift_tracy_markers::end();
#if SWIFT_TRACY_ENABLED
  ___tracy_emit_zone_end(___tracy_c_zone_context{zone.id, zone.active});
#else
  (void)zone;
#endif
}

extern "C" void swift_tracy_zone_value(SwiftTracyZoneContext zone, uint64_t value)
{
#if SWIFT_TRACY_ENABLED
  ___tracy_emit_zone_value(___tracy_c_zone_context{zone.id, zone.active}, value);
#else
  (void)zone;
  (void)value;
#endif
}

extern "C" void swift_tracy_zone_text(
    SwiftTracyZoneContext zone,
    const char *text,
    size_t textLength)
{
#if SWIFT_TRACY_ENABLED
  ___tracy_emit_zone_text(___tracy_c_zone_context{zone.id, zone.active}, text, textLength);
#else
  (void)zone;
  (void)text;
  (void)textLength;
#endif
}

extern "C" void swift_tracy_set_thread_name(const char *name, size_t nameLength)
{
#if SWIFT_TRACY_ENABLED
  auto copy = stringFromBytes(name, nameLength);
  ___tracy_set_thread_name(copy.c_str());
#else
  (void)name;
  (void)nameLength;
#endif
}

extern "C" void swift_tracy_message(const char *text, size_t textLength)
{
  swift_tracy_markers::instant(text, textLength);
#if SWIFT_TRACY_ENABLED
  ___tracy_emit_logString(kTracySeverityInfo, 0, 0, textLength, text);
#else
  (void)text;
  (void)textLength;
#endif
}

extern "C" void swift_tracy_message_color(
    const char *text,
    size_t textLength,
    uint32_t color)
{
  swift_tracy_markers::instant(text, textLength);
#if SWIFT_TRACY_ENABLED
  ___tracy_emit_logString(kTracySeverityInfo, static_cast<int32_t>(color), 0, textLength, text);
#else
  (void)text;
  (void)textLength;
  (void)color;
#endif
}

extern "C" void swift_tracy_plot(const char *name, double value)
{
  // atrace counters carry integers only, so a real-valued plot reaches
  // Tracy alone.
#if SWIFT_TRACY_ENABLED
  const auto *stableName = internString(name, std::strlen(name));
  if (stableName != nullptr) {
    ___tracy_emit_plot(stableName, value);
  }
#else
  (void)name;
  (void)value;
#endif
}

extern "C" void swift_tracy_plot_int(const char *name, int64_t value)
{
  swift_tracy_markers::counter(name, value);
#if SWIFT_TRACY_ENABLED
  const auto *stableName = internString(name, std::strlen(name));
  if (stableName != nullptr) {
    ___tracy_emit_plot_int(stableName, value);
  }
#else
  (void)name;
  (void)value;
#endif
}

extern "C" void swift_tracy_frame_mark_start(const char *name)
{
  swift_tracy_markers::asyncBegin(name);
#if SWIFT_TRACY_ENABLED
  const auto *stableName = internString(name, std::strlen(name));
  if (stableName != nullptr) ___tracy_emit_frame_mark_start(stableName);
#else
  (void)name;
#endif
}

extern "C" void swift_tracy_frame_mark_end(const char *name)
{
  swift_tracy_markers::asyncEnd(name);
#if SWIFT_TRACY_ENABLED
  const auto *stableName = internString(name, std::strlen(name));
  if (stableName != nullptr) ___tracy_emit_frame_mark_end(stableName);
#else
  (void)name;
#endif
}

extern "C" void swift_tracy_frame_mark(void)
{
#if SWIFT_TRACY_ENABLED
  ___tracy_emit_frame_mark(nullptr);
#endif
}

extern "C" void swift_tracy_gpu_new_context(
    uint8_t context,
    int64_t gpuTime,
    float period,
    const char *name,
    size_t nameLength)
{
#if SWIFT_TRACY_ENABLED
  // Type 0 is Tracy's unspecified GPU API: the engine's backends report
  // through one path regardless of the API they drive.
  ___tracy_emit_gpu_new_context_serial(___tracy_gpu_new_context_data{
      .gpuTime = gpuTime, .period = period, .context = context, .flags = 0, .type = 0});
  // Tracy keeps the name pointer, so it must outlive the process's capture.
  const char *interned = internString(name, nameLength);
  ___tracy_emit_gpu_context_name_serial(___tracy_gpu_context_name_data{
      .context = context,
      .name = interned,
      .len = static_cast<uint16_t>(std::min<size_t>(nameLength, UINT16_MAX))});
#else
  (void)context;
  (void)gpuTime;
  (void)period;
  (void)name;
  (void)nameLength;
#endif
}

extern "C" void swift_tracy_gpu_zone(
    uint8_t context,
    uint16_t startQuery,
    uint16_t endQuery,
    int64_t start,
    int64_t end,
    const char *name,
    size_t nameLength)
{
#if SWIFT_TRACY_ENABLED
  static constexpr char file[] = "gpu";
  const auto *loc = sourceLocation(name, nameLength, nullptr, 0, file, sizeof file - 1, 0, 0);
  if (loc == nullptr) {
    return;
  }
  ___tracy_emit_gpu_zone_begin_serial(___tracy_gpu_zone_begin_data{
      .srcloc = reinterpret_cast<uint64_t>(loc), .queryId = startQuery, .context = context});
  ___tracy_emit_gpu_zone_end_serial(
      ___tracy_gpu_zone_end_data{.queryId = endQuery, .context = context});
  ___tracy_emit_gpu_time_serial(
      ___tracy_gpu_time_data{.gpuTime = start, .queryId = startQuery, .context = context});
  ___tracy_emit_gpu_time_serial(
      ___tracy_gpu_time_data{.gpuTime = end, .queryId = endQuery, .context = context});
#else
  (void)context;
  (void)startQuery;
  (void)endQuery;
  (void)start;
  (void)end;
  (void)name;
  (void)nameLength;
#endif
}

#include <atomic>

extern "C" int swift_tracy_gpu_allocate_context(void)
{
  static std::atomic<int> next{0};
  int context = next.fetch_add(1, std::memory_order_relaxed);
  return context < 255 ? context : -1;
}

#if SWIFT_TRACY_ENABLED

#include <map>
#include <time.h>

namespace {

// One Tracy GPU context per interval track, ticking in CLOCK_MONOTONIC
// nanoseconds, so an interval's times need no calibration of their own.
struct IntervalTrack {
  uint8_t context;
  uint16_t nextQuery;
};

std::mutex intervalTracksMutex;
std::map<std::string, IntervalTrack> intervalTracks;

} // namespace

#endif

extern "C" void swift_tracy_interval(
    const char *track,
    size_t trackLength,
    const char *name,
    size_t nameLength,
    uint64_t start,
    uint64_t end)
{
  swift_tracy_markers::interval(track, trackLength, name, nameLength, start, end);
#if SWIFT_TRACY_ENABLED
  uint8_t context;
  uint16_t query;
  {
    std::lock_guard<std::mutex> lock(intervalTracksMutex);
    std::string key(track, trackLength);
    auto found = intervalTracks.find(key);
    if (found == intervalTracks.end()) {
      int allocated = swift_tracy_gpu_allocate_context();
      if (allocated < 0) return;
      timespec now{};
      clock_gettime(CLOCK_MONOTONIC, &now);
      swift_tracy_gpu_new_context(
          static_cast<uint8_t>(allocated),
          static_cast<int64_t>(now.tv_sec) * 1000000000 + now.tv_nsec, 1.0f, track, trackLength);
      found = intervalTracks.emplace(key, IntervalTrack{static_cast<uint8_t>(allocated), 0}).first;
    }
    context = found->second.context;
    query = found->second.nextQuery;
    found->second.nextQuery = static_cast<uint16_t>(query + 2);
  }
  swift_tracy_gpu_zone(
      context, query, static_cast<uint16_t>(query + 1), static_cast<int64_t>(start),
      static_cast<int64_t>(end), name, nameLength);
#else
  (void)track;
  (void)trackLength;
  (void)name;
  (void)nameLength;
  (void)start;
  (void)end;
#endif
}
