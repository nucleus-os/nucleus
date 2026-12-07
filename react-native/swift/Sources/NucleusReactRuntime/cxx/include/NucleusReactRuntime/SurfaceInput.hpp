#pragma once

#include <string>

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

// A mounted `ScrollView`'s scroll events, as React Native's
// `ScrollViewEventEmitter` names them.
enum class ScrollEventType : int {
  Scroll = 0,
  BeginDrag = 1,
  EndDrag = 2,
  MomentumBegin = 3,
  MomentumEnd = 4,
};

// React Native's scroll event payload. `velocity` (points per millisecond) and
// `targetContentOffset` are read for `EndDrag` alone.
struct ScrollMetrics {
  double contentOffsetX{0};
  double contentOffsetY{0};
  double contentWidth{0};
  double contentHeight{0};
  double containerWidth{0};
  double containerHeight{0};
  double insetTop{0};
  double insetLeft{0};
  double insetBottom{0};
  double insetRight{0};
  double velocityX{0};
  double velocityY{0};
  double targetContentOffsetX{0};
  double targetContentOffsetY{0};
  // Monotonic seconds.
  double timestamp{0};
};

// A mounted `TextInput`'s events, as React Native's `TextInputEventEmitter`
// names them.
enum class TextInputEventType : int {
  Focus = 0,
  Blur = 1,
  Change = 2,
  SelectionChange = 3,
  SubmitEditing = 4,
  EndEditing = 5,
  ContentSizeChange = 6,
};

// A mounted `<Image>`'s load events, as React Native's `ImageEventEmitter`
// names them.
enum class ImageEventType : int {
  LoadStart = 0,
  Load = 1,
  Error = 2,
  LoadEnd = 3,
};

// React Native's text input event payload.
struct TextInputMetrics {
  std::string text;
  // UTF-16 offsets.
  int selectionStart{0};
  int selectionEnd{0};
  int eventCount{0};
  double contentWidth{0};
  double contentHeight{0};
  double containerWidth{0};
  double containerHeight{0};
};

} // namespace nucleus::react
