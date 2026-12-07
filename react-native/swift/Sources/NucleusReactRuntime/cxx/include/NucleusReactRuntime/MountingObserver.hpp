#pragma once

#include <cstdint>
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace nucleus::react {

enum class MountEventType : int {
  Create = 1,
  Delete = 2,
  Insert = 3,
  Remove = 4,
  Update = 5,
};

enum class MountComponentKind : int {
  Other = 0,
  Root = 1,
  View = 2,
  Text = 3,
  Image = 4,
  ScrollView = 5,
};

enum class TextAlignment : int {
  Natural = 0,
  Leading = 1,
  Center = 2,
  Trailing = 3,
};

enum class LineBreakMode : int {
  Clipping = 0,
  TruncatingTail = 1,
  WordWrapping = 2,
};

struct Color {
  float red;
  float green;
  float blue;
  float alpha;
};

struct Rect {
  double x;
  double y;
  double width;
  double height;
};

// How a view takes part in hit testing: React Native's `pointerEvents`.
enum class PointerEvents : int {
  Auto = 0,
  None = 1,
  BoxNone = 2,
  BoxOnly = 3,
};

// The pointer shape over a view: React Native's `cursor` style, narrowed to
// the shapes NucleusUI draws. `Auto` inherits from the view beneath.
enum class Cursor : int {
  Auto = 0,
  Arrow = 1,
  PointingHand = 2,
  Text = 3,
  Crosshair = 4,
  NotAllowed = 5,
  Grab = 6,
  Grabbing = 7,
  ResizeLeftRight = 8,
  ResizeUpDown = 9,
  ResizeNorthWestSouthEast = 10,
  ResizeNorthEastSouthWest = 11,
  Wait = 12,
  Help = 13,
};

struct BorderEdge {
  float width;
  Color color;
};

// A 4x4 transform in React Native's (and Core Animation's) order: `m41` and
// `m42` are the translation. It applies about the view's center, with
// `transformOrigin` already folded in.
struct Transform3D {
  double m11, m12, m13, m14;
  double m21, m22, m23, m24;
  double m31, m32, m33, m34;
  double m41, m42, m43, m44;
};

// An outer drop shadow. `blurRadius` is the CSS blur radius (twice the
// Gaussian standard deviation); `color` carries the shadow's opacity.
struct Shadow {
  double offsetX;
  double offsetY;
  double blurRadius;
  Color color;
};

struct EdgeInsets {
  double top;
  double left;
  double bottom;
  double right;
};

// The resolved `ViewProps` of a mounted view: what every path that applies
// view props to NucleusUI (the mount and Reanimated's synchronous updates)
// reads, so they cannot interpret a prop differently.
struct ViewStyle {
  double opacity;
  Transform3D transform;
  std::optional<Color> backgroundColor;
  BorderEdge borderTop;
  BorderEdge borderRight;
  BorderEdge borderBottom;
  BorderEdge borderLeft;
  double radiusTopLeft;
  double radiusTopRight;
  double radiusBottomRight;
  double radiusBottomLeft;
  bool clipsToBounds;
  std::optional<Shadow> shadow;
  PointerEvents pointerEvents;
  EdgeInsets hitSlop;
  bool backfaceHidden;
  Cursor cursor;
};

// Where `snapToInterval` aligns a snap point within the scroll view.
enum class SnapAlignment : int {
  Start = 0,
  Center = 1,
  End = 2,
};

// The props and state of a mounted `ScrollView` that NucleusUI's scroll view
// takes. The content size is the Fabric state's bounding rectangle of the
// scroll view's children; `initialContentOffset` is the `contentOffset` prop,
// which applies when the view is created.
struct ScrollViewContent {
  double contentWidth;
  double contentHeight;
  bool scrollEnabled;
  bool horizontal;
  bool showsHorizontalScrollIndicator;
  bool showsVerticalScrollIndicator;
  bool pagingEnabled;
  double snapToInterval;
  std::vector<double> snapToOffsets;
  bool snapToStart;
  bool snapToEnd;
  SnapAlignment snapToAlignment;
  bool disableIntervalMomentum;
  EdgeInsets contentInset;
  double initialContentOffsetX;
  double initialContentOffsetY;
  // Milliseconds between `onScroll` events; 0 sends one for every change.
  double scrollEventThrottle;
};

struct TextAttributes {
  std::string fontFamily;
  float fontSize;
  int fontWeight;
  int fontSlant;
  std::optional<Color> textColor;
  double lineHeight;
  TextAlignment alignment;
  int maximumNumberOfLines;
  LineBreakMode lineBreakMode;
};

// Value-type mount mutation. Create and update carry the component's
// resolved content; structural mutations carry tags and the index alone.
struct MountMutation {
  std::int32_t surfaceId;
  MountEventType type;
  std::int32_t tag;
  std::int32_t parentTag;
  std::int32_t oldTag;
  std::int32_t newTag;
  int index;
  MountComponentKind componentKind;
  std::string componentName;
  std::optional<std::string> nativeId;
  Rect frame;
  // Present for every view-backed component other than the root.
  std::optional<ViewStyle> style;
  std::optional<std::string> text;
  std::optional<TextAttributes> textAttributes;
  // Source URI for `<Image>` components. The Swift consumer
  // resolves this through the substrate image registry; only
  // present when the mutation targets an Image component.
  std::optional<std::string> imageSource;
  // Present when the mutation targets a `ScrollView`.
  std::optional<ScrollViewContent> scrollView;
};

// Abstract C++ observer of Fabric mount mutations. C++ code in
// `ReactRuntimeHost.cpp` holds a `std::shared_ptr<MountingObserver>`
// and, for each Fabric scheduler transaction, calls
// `didMount(mutation)` for every mutation in the transaction followed
// by a single `didFinishTransaction(surfaceId)` to mark the batch
// boundary. A command React dispatches to a mounted view (`scrollTo`) arrives
// through `didDispatchCommand`, after every transaction already finished, so
// it applies to the views those transactions mounted.
//
class MountingObserver {
 public:
  virtual ~MountingObserver() = default;
  virtual void didMount(const MountMutation &mutation) = 0;
  virtual void didFinishTransaction(std::int32_t surfaceId) = 0;
  // `argumentsJson` is the command's arguments as a JSON array.
  virtual void didDispatchCommand(
      std::int32_t surfaceId,
      std::int32_t tag,
      const std::string &name,
      const std::string &argumentsJson) = 0;
};

using MountDidMount = std::function<void(const MountMutation &mutation)>;
using MountDidFinish = std::function<void(std::int32_t surfaceId)>;
using MountDidDispatchCommand = std::function<void(
    std::int32_t surfaceId,
    std::int32_t tag,
    const std::string &name,
    const std::string &argumentsJson)>;

std::shared_ptr<MountingObserver> makeMountingObserver(
    MountDidMount didMount,
    MountDidFinish didFinish,
    MountDidDispatchCommand didDispatchCommand) noexcept;

} // namespace nucleus::react
