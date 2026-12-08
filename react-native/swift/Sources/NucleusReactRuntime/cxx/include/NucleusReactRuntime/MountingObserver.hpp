#pragma once

#include <NucleusReactRuntime/ImageLoader.hpp>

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
  TextInput = 6,
};

// A paragraph's alignment, as React Native's `textAlign` names it.
enum class TextAlignment : int {
  Natural = 0,
  Left = 1,
  Center = 2,
  Right = 3,
  Justified = 4,
};

// Where a paragraph limited to `numberOfLines` elides the text it cuts.
enum class EllipsizeMode : int {
  Clip = 0,
  Head = 1,
  Middle = 2,
  Tail = 3,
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

// One fragment of a paragraph's attributed string, its attributes resolved
// from the nested `Text` components it comes from.
struct TextFragment {
  std::string text;
  // The `Text` component the fragment belongs to, whose handlers a press on
  // the fragment reaches.
  std::int32_t tag;
  std::string fontFamily;
  float fontSize;
  // The CSS weight, 100 to 900.
  int fontWeight;
  bool italic;
  std::optional<Color> color;
  std::optional<Color> backgroundColor;
  float letterSpacing;
  // 0 when the fragment sets none.
  float lineHeight;
  bool underline;
  bool strikethrough;
  std::optional<Color> decorationColor;
  // An inline view, which takes no text.
  bool isAttachment;
};

// A paragraph's text and the attributes that lay it out.
struct AttributedParagraph {
  std::vector<TextFragment> fragments;
  // 0 lays out every line.
  int maximumNumberOfLines;
  EllipsizeMode ellipsizeMode;
  TextAlignment alignment;
  // Whether the reader may select and copy the text.
  bool selectable;
};

// What a `return` key does in a text input: React Native's `submitBehavior`,
// resolved for single-line and multiline inputs.
enum class SubmitBehavior : int {
  Submit = 0,
  BlurAndSubmit = 1,
  Newline = 2,
};

// A mounted `TextInput`'s props and the text its Fabric state holds.
struct TextInputContent {
  // The text the state holds, which the input shows when its event count is
  // current.
  std::string text;
  // The state's event count: the number of native edits it reflects.
  std::int64_t mostRecentEventCount;
  std::string placeholder;
  std::optional<Color> placeholderColor;
  std::optional<Color> selectionColor;
  std::optional<Color> cursorColor;
  // The attributes typed text takes.
  TextFragment textStyle;
  TextAlignment alignment;
  bool editable;
  bool multiline;
  bool secureTextEntry;
  bool autoFocus;
  bool clearTextOnFocus;
  bool selectTextOnFocus;
  // The longest text the input accepts; negative when unlimited.
  int maxLength;
  // The `selection` prop, when set.
  bool hasSelection;
  int selectionStart;
  int selectionEnd;
  SubmitBehavior submitBehavior;
  // The input's padding and border, which inset its text.
  double insetTop;
  double insetLeft;
  double insetBottom;
  double insetRight;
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

// React Native's `Image` resize modes, as Fabric numbers them.
enum class ImageResizeMode : int {
  Cover = 0,
  Contain = 1,
  Stretch = 2,
  Center = 3,
  Repeat = 4,
  None = 5,
};

// How an image source's `cache` asks the image cache to answer it.
enum class ImageCachePolicy : int {
  Default = 0,
  Reload = 1,
  ForceCache = 2,
  OnlyIfCached = 3,
};

// What an `<Image>` shows: the source Fabric chose for the view's size and
// the display scale, and the props that style it.
struct ImageContent {
  // The chosen source's URI; empty when the image has none.
  std::string uri;
  // The headers a remote source's request sends, and its cache policy.
  std::vector<ImageHeader> headers;
  ImageCachePolicy cache{ImageCachePolicy::Default};
  // The size the chosen source states, in points, and the scale its pixels
  // are at; a size of 0 is unstated.
  double sourceWidth{0};
  double sourceHeight{0};
  double sourceScale{1};
  // `defaultSource`, shown until `uri` loads; empty when absent.
  std::string defaultSource;
  ImageResizeMode resizeMode{ImageResizeMode::Cover};
  std::optional<Color> tintColor;
  double blurRadius{0};
};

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
  // Present when the mutation targets a paragraph.
  std::optional<AttributedParagraph> paragraph;
  // Present when the mutation targets a text input.
  std::optional<TextInputContent> textInput;
  // Present when the mutation targets an `<Image>`.
  std::optional<ImageContent> image;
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

/// The observer as the runtime host holds it; named so Swift can return one.
using SharedMountingObserver = std::shared_ptr<MountingObserver>;

SharedMountingObserver makeMountingObserver(
    MountDidMount didMount,
    MountDidFinish didFinish,
    MountDidDispatchCommand didDispatchCommand) noexcept;

} // namespace nucleus::react
