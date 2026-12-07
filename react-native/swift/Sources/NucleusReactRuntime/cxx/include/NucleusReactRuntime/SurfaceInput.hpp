#pragma once

#include <cstdint>

namespace nucleus::react {

// Native input delivered to a running surface, already hit-tested to the
// mounted component view it targets. The runtime turns it into React Native's
// touch events and W3C pointer events on that view's event emitter.

enum class TouchPhase : int {
  Start = 0,
  Move = 1,
  End = 2,
  Cancel = 3,
};

// One touch point. Desktop pointers report as a single touch whose
// `identifier` is stable for the press, as React Native's iOS handler does.
struct TouchInput {
  std::int32_t surfaceId{0};
  std::int32_t target{0};
  std::int32_t identifier{0};
  // Surface (root view) coordinates.
  double pageX{0};
  double pageY{0};
  // Coordinates in the target view.
  double offsetX{0};
  double offsetY{0};
  double screenX{0};
  double screenY{0};
  float force{0};
  // Monotonic seconds.
  double timestamp{0};
};

enum class PointerPhase : int {
  Down = 0,
  Move = 1,
  Up = 2,
  Cancel = 3,
  // The pointer left the surface: React Native ends hover on every view.
  Leave = 4,
};

enum class PointerKind : int {
  Mouse = 0,
  Pen = 1,
  Touch = 2,
};

struct PointerInput {
  std::int32_t surfaceId{0};
  std::int32_t target{0};
  std::int32_t pointerId{0};
  PointerKind kind{PointerKind::Mouse};
  // Surface (root view) coordinates.
  double clientX{0};
  double clientY{0};
  // Coordinates in the target view.
  double offsetX{0};
  double offsetY{0};
  double screenX{0};
  double screenY{0};
  float pressure{0};
  // W3C `button` (the button that changed, -1 for none) and `buttons` (the
  // mask held).
  std::int32_t button{-1};
  std::int32_t buttons{0};
  bool ctrlKey{false};
  bool shiftKey{false};
  bool altKey{false};
  bool metaKey{false};
  // Monotonic seconds.
  double timestamp{0};
};

} // namespace nucleus::react
