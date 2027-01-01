#include "SystemTraceMarkers.h"
#include <TracyBridge/TraceBridge.h>

#if defined(__linux__)

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cinttypes>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <mutex>
#include <time.h>
#include <unistd.h>

namespace swift_tracy_markers {
namespace {

// The trace_marker descriptor, or -1 when markers are off.
std::atomic<int> markerDescriptor{-1};
std::once_flag opened;

int descriptor()
{
  std::call_once(opened, [] {
    const char *requested = std::getenv("BITMEADOW_TRACE_MARKERS");
    if (requested == nullptr || std::strcmp(requested, "1") != 0) return;
    int fd = open("/sys/kernel/tracing/trace_marker", O_WRONLY | O_CLOEXEC);
    if (fd < 0) {
      // A trace without this process's markers says why once, in its log.
      std::fprintf(
          stderr,
          "BITMEADOW_TRACE_MARKERS is set but /sys/kernel/tracing/trace_marker did not open (%s); "
          "tools/system-tracing/install grants it\n",
          std::strerror(errno));
      return;
    }
    markerDescriptor.store(fd, std::memory_order_release);
  });
  return markerDescriptor.load(std::memory_order_acquire);
}

// Write one marker. The kernel records each write whole, as one event.
__attribute__((format(printf, 2, 3))) void emit(int fd, const char *format, ...)
{
  char buffer[512];
  va_list arguments;
  va_start(arguments, format);
  int length = std::vsnprintf(buffer, sizeof(buffer), format, arguments);
  va_end(arguments);
  if (length <= 0) return;
  size_t size = std::min<size_t>(static_cast<size_t>(length), sizeof(buffer) - 1);
  (void)!write(fd, buffer, size);
}

// A marker's fields are separated by '|' and it ends at a newline, so text
// carries neither.
size_t sanitized(const char *text, size_t length, char *out, size_t capacity)
{
  size_t count = std::min(length, capacity);
  for (size_t index = 0; index < count; ++index) {
    char character = text[index];
    out[index] = (character == '|' || character == '\n' || character == '\0') ? ' ' : character;
  }
  return count;
}

// An async slice's cookie: one name, one track.
uint64_t cookie(const char *name)
{
  uint64_t hash = 1469598103934665603ull;
  for (const char *character = name; *character != '\0'; ++character) {
    hash = (hash ^ static_cast<unsigned char>(*character)) * 1099511628211ull;
  }
  return hash & 0x7fffffffffffffffull;
}

} // namespace

bool enabled() { return descriptor() >= 0; }

void begin(const char *name, size_t nameLength)
{
  int fd = descriptor();
  if (fd < 0) return;
  char clean[256];
  size_t length = sanitized(name, nameLength, clean, sizeof(clean));
  emit(fd, "B|%d|%.*s", getpid(), static_cast<int>(length), clean);
}

void end()
{
  int fd = descriptor();
  if (fd < 0) return;
  emit(fd, "E|%d", getpid());
}

void counter(const char *name, int64_t value)
{
  int fd = descriptor();
  if (fd < 0) return;
  char clean[256];
  size_t length = sanitized(name, std::strlen(name), clean, sizeof(clean));
  emit(fd, "C|%d|%.*s|%" PRId64, getpid(), static_cast<int>(length), clean, value);
}

void instant(const char *text, size_t textLength)
{
  int fd = descriptor();
  if (fd < 0) return;
  char clean[384];
  size_t length = sanitized(text, textLength, clean, sizeof(clean));
  emit(fd, "I|%d|%.*s", getpid(), static_cast<int>(length), clean);
}

void asyncBegin(const char *name)
{
  int fd = descriptor();
  if (fd < 0) return;
  char clean[256];
  size_t length = sanitized(name, std::strlen(name), clean, sizeof(clean));
  emit(fd, "S|%d|%.*s|%" PRIu64, getpid(), static_cast<int>(length), clean, cookie(name));
}

void asyncEnd(const char *name)
{
  int fd = descriptor();
  if (fd < 0) return;
  char clean[256];
  size_t length = sanitized(name, std::strlen(name), clean, sizeof(clean));
  emit(fd, "F|%d|%.*s|%" PRIu64, getpid(), static_cast<int>(length), clean, cookie(name));
}

void interval(
    const char *track,
    size_t trackLength,
    const char *name,
    size_t nameLength,
    uint64_t start,
    uint64_t end)
{
  int fd = descriptor();
  if (fd < 0) return;
  char cleanTrack[128];
  char cleanName[256];
  size_t trackSize = sanitized(track, trackLength, cleanTrack, sizeof(cleanTrack));
  size_t nameSize = sanitized(name, nameLength, cleanName, sizeof(cleanName));
  emit(fd, "bitmeadow-interval|%d|%.*s|%" PRIu64 "|%" PRIu64 "|%.*s", getpid(),
       static_cast<int>(trackSize), cleanTrack, start, end, static_cast<int>(nameSize), cleanName);
}

extern "C" void swift_tracy_report(const char *fields, size_t length)
{
  int fd = descriptor();
  // Keep the entire report, including PID and timestamp, in one emit.
  if (fd < 0 || length > 440) return;
  timespec now{};
  if (clock_gettime(CLOCK_MONOTONIC, &now) != 0) return;
  uint64_t at = static_cast<uint64_t>(now.tv_sec) * 1000000000 + now.tv_nsec;
  emit(fd, "bitmeadow-report|%d|%" PRIu64 "|%.*s", getpid(), at,
       static_cast<int>(length), fields);
}

} // namespace swift_tracy_markers

#else

// Other platforms record no system trace markers.
extern "C" void swift_tracy_report(const char *, size_t) {}
namespace swift_tracy_markers {
bool enabled() { return false; }
void begin(const char *, size_t) {}
void end() {}
void counter(const char *, int64_t) {}
void instant(const char *, size_t) {}
void asyncBegin(const char *) {}
void asyncEnd(const char *) {}
void interval(const char *, size_t, const char *, size_t, uint64_t, uint64_t) {}
} // namespace swift_tracy_markers

#endif
