// SkiaGraphite exposes drawing independently of device creation.
// The native context factories here support Metal, Vulkan and, on Windows,
// Dawn on D3D12.
//
// The surface is concrete typed classes. `sk_sp`, `std::unique_ptr`, Skia templates, and
// raw graphics headers stay private to the implementation. This header exposes
// Swift-friendly value types (each façade is a small handle holding a shared
// pointer to its hidden Impl). Exceptions are disabled across the boundary;
// failures surface as `Status` / `isValid()` rather than throws.
//
// The façade creates a Graphite context and records the full
// recorder → offscreen surface → canvas → image snapshot → recording → submit path.
// It supports a `Paint` value type (alpha, blend mode, Gaussian blur, saturation),
// save/restore/saveLayer + clip rect/rrect, source-rect image draws, a
// runtime-effect `Shader` (foreground vibrancy), and raster readback. The
// A backend-texture `Image` wraps an imported DMA-BUF `VkImage` through the
// texture registry.

#pragma once

#include <cstdint>
#include <memory>
#include <span>
#include <string>
#include <vector>
#include <swift/bridging>

#if defined(__has_feature) &&                                               \
    (__has_feature(bounds_attributes) ||                                    \
     __has_feature(bounds_safety_attributes))
#define NUCLEUS_COUNTED_BY_OR_NULL(count)                                     \
    __attribute__((__counted_by_or_null__(count)))
#else
#define NUCLEUS_COUNTED_BY_OR_NULL(count)
#endif

namespace nucleus::skia {

struct GraphiteInternalAccess;

// libc++ ABI v2 gives shared_ptr trivial_abi. Swift uses register passing
// eligibility to classify imported values and can then omit both retain
// and release. A user-provided destructor makes ownership visible to the
// importer. Preserve the ordinary shared_ptr copy and move operations.
#define NUCLEUS_SKIA_OWNED_VALUE(Type)                 \
    Type(const Type &) noexcept = default;             \
    Type(Type &&) noexcept = default;                  \
    Type &operator=(const Type &) noexcept = default;  \
    Type &operator=(Type &&) noexcept = default;       \
    ~Type() noexcept {}

#if defined(__APPLE__)
/// The Metal device and command queue for Graphite context creation, as
/// `CFTypeRef` values (`id<MTLDevice>`, `id<MTLCommandQueue>`). The context
/// retains both for its lifetime; the descriptor itself borrows them.
struct MetalContextDescriptor {
    const void *device = nullptr;
    const void *queue = nullptr;
};
#else
/// Vulkan handles for Graphite context creation. The handles are borrowed: the
/// façade never destroys the instance, device, or queue, and keeps them alive
/// by retaining `deviceOwner`. The extension name arrays must outlive the
/// `makeGraphiteVulkanContext` call only.
struct VulkanContextDescriptor {
    /// A retained reference to the owner of the device. The context takes it
    /// on every path, keeps it while any object of the context lives, and
    /// then passes it to `releaseDeviceOwner`, so the device outlives every
    /// Graphite object built on it. Required.
    void *deviceOwner = nullptr;
    void (*releaseDeviceOwner)(void *) = nullptr;
    void *instance = nullptr;        // VkInstance
    void *physicalDevice = nullptr;  // VkPhysicalDevice
    void *device = nullptr;          // VkDevice
    void *queue = nullptr;           // VkQueue
    uint32_t graphicsQueueIndex = 0;
    uint32_t maxApiVersion = 0;
    uint32_t instanceExtensionCount = 0;
    const char *const * NUCLEUS_COUNTED_BY_OR_NULL(instanceExtensionCount)
        instanceExtensions = nullptr;
    uint32_t deviceExtensionCount = 0;
    const char *const * NUCLEUS_COUNTED_BY_OR_NULL(deviceExtensionCount)
        deviceExtensions = nullptr;
    /// The VkPhysicalDeviceFeatures2 chain the device was created with.
    /// Graphite uses no feature it does not name. Read during the make call
    /// only.
    const void *deviceFeatures = nullptr;
    /// The file `GraphiteContext::syncPipelineData` stores the context's
    /// pipeline cache to, so later contexts on the same device skip the
    /// compiles this one made. Its directory must exist. Null keeps nothing
    /// across contexts. Read during the make call only.
    const char *pipelineCachePath = nullptr;
    /// The file the context's pipeline cache loads when it is created: the
    /// one it stores to, or one another program stored for the same device.
    /// Null loads nothing. Read during the make call only, and only with
    /// `pipelineCachePath`.
    const char *pipelineCacheSourcePath = nullptr;
};
#endif

#undef NUCLEUS_COUNTED_BY_OR_NULL

/// Typed result of a fallible façade operation.
enum class Status : int32_t {
    ok = 0,
    contextCreationFailed = 1,
    surfaceCreationFailed = 2,
    recordingFailed = 3,
    submitFailed = 4,
    invalidArgument = 5,
    /// The render device is lost. Nothing more runs on it, and whatever was
    /// made on it is made again on a new device.
    deviceLost = 6,
};

/// Exact result returned by Skia when one Recording is inserted.
enum class RecordingInsertStatus : int32_t {
    notAttempted = -1,
    success = 0,
    invalidRecording = 1,
    promiseImageInstantiationFailed = 2,
    addCommandsFailed = 3,
    asyncShaderCompilesFailed = 4,
    outOfOrderRecording = 5,
};

/// Complete result of one façade submission. `contextUsable` is false only for
/// insertion failures whose Skia contract leaves command-buffer state
/// unrecoverable or unknown.
struct SubmissionResult {
    Status status = Status::invalidArgument;
    RecordingInsertStatus insertStatus = RecordingInsertStatus::notAttempted;
    bool contextUsable = true;
    std::string diagnostic;

    bool isOk() const noexcept { return status == Status::ok; }
};

enum class SubmissionCallbackResult : int32_t {
    success = 0,
    failed = 1,
};

struct Color {
    float r = 0;
    float g = 0;
    float b = 0;
    float a = 1;
};

struct RectF {
    float x = 0;
    float y = 0;
    float width = 0;
    float height = 0;
};

/// Per-corner rounded-rect radii in destination pixels (mirrors the FramePlan
/// `RRectMask` corner layout). All-zero radii degrade to a plain rect.
struct RRectRadii {
    float topLeft = 0;
    float topRight = 0;
    float bottomRight = 0;
    float bottomLeft = 0;
};

/// A filled rounded rectangle with independently colored inset border edges.
/// Border widths are measured inward from `rect`; negative widths clamp to zero.
struct StyledRRect {
    RectF rect;
    RRectRadii radii;
    Color background;
    float borderTopWidth = 0;
    float borderRightWidth = 0;
    float borderBottomWidth = 0;
    float borderLeftWidth = 0;
    Color borderTopColor;
    Color borderRightColor;
    Color borderBottomColor;
    Color borderLeftColor;
};

/// The Porter-Duff / separable blend subset the compositor uses. Mirrors the
/// `FramePlan` quad blend modes; lowered to `SkBlendMode` at the draw call.
enum class BlendMode : int32_t {
    srcOver = 0,
    src = 1,
    multiply = 2,
    screen = 3,
    plus = 4,
    overlay = 5,
    dstIn = 6,
    dstOut = 7,
};

class Shader;

enum class PaintStyle : int32_t {
    fill = 0,
    stroke = 1,
    strokeAndFill = 2,
};

enum class StrokeCap : int32_t {
    butt = 0,
    round = 1,
    square = 2,
};

enum class StrokeJoin : int32_t {
    miter = 0,
    round = 1,
    bevel = 2,
};

/// Value-type draw parameters for the composite. POD + an optional `Shader`
/// reference passed alongside the draw (kept out of the struct so it stays
/// trivially copyable across the interop boundary). `blurSigma > 0` attaches a
/// Gaussian blur image filter; `saturation != 1` attaches a saturation color
/// matrix — both used by the backdrop path.
struct Paint {
    Color color;          // default opaque black; the fill/tint color
    float alpha = 1;      // multiplies the source alpha
    BlendMode blend = BlendMode::srcOver;
    bool antialias = true;
    float blurSigma = 0;  // > 0 → Gaussian blur image filter
    float saturation = 1; // != 1 → saturation color matrix
    // Recolour an image by its alpha, preserving shape and dropping colour.
    // Applies to image draws; a shape already paints in `color`.
    bool tintsImage = false;
    // An image rect drawn smaller than its source, by more than a pixel,
    // averages every source pixel each destination pixel covers, up to a
    // quarter of the size. Otherwise it blends the nearest four, which skips
    // some and turns fine lines into beats. The canvas may only be
    // translated or turned by quarters: the ratio is `src` to `dst`.
    bool averagesWhenShrunk = false;
    // Stroke parameters. `style` defaults to fill, which is why a command
    // carrying only a `strokeWidth` used to paint solid.
    PaintStyle style = PaintStyle::fill;
    float strokeWidth = 0;
    StrokeCap strokeCap = StrokeCap::butt;
    StrokeJoin strokeJoin = StrokeJoin::miter;
    float miter = 4;
};

/// Validate stable Nucleus wire values before forming façade enums. These are
/// the only entry points paint-command rasterization uses for enum lowering;
/// an unknown value leaves `paint` unchanged and returns false.
bool setPaintBlend(Paint &paint, int32_t raw) noexcept;
bool setPaintStyle(Paint &paint, int32_t raw) noexcept;
bool setPaintStrokeCap(Paint &paint, int32_t raw) noexcept;
bool setPaintStrokeJoin(Paint &paint, int32_t raw) noexcept;

class Recorder;
class Recording;
class Surface;
class Canvas;
class RasterImage;
class Image;
#if defined(_WIN32)
class DawnSharedTexture;
#endif
class ColorSpace;

/// The color space an image's values are interpreted in: Skia converts an
/// image drawn into a surface from its space to the surface's. Invalid when
/// its description could not be built.
class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED ColorSpace {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(ColorSpace)
    /// Seven transfer coefficients followed by the row-major XYZ D50 matrix.
    bool copyCalibration(std::span<float> values [[clang::noescape]]) const noexcept;
    ColorSpace() noexcept;
    explicit ColorSpace(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;

private:
    friend struct GraphiteInternalAccess;
    std::shared_ptr<Impl> impl_;
};

/// How a color space's encoded values decode to linear light.
enum class TransferKind : uint8_t {
    /// The skcms parametric curve: seven parameters `g, a, b, c, d, e, f`,
    /// `y = (a·x + b)^g + e` from `d` up and `c·x + f` below, mirrored
    /// through the origin for negative values.
    parametric = 0,
    /// SMPTE ST 2084: one parameter, the luminance in cd/m² that decodes
    /// to 1.0, the reference white.
    perceptualQuantizer = 1,
    /// ARIB STD-B67: three parameters, the reference white and peak
    /// luminances in cd/m² and the system gamma.
    hybridLogGamma = 2,
};

/// A color space from a transfer function and primaries with their white
/// point as eight CIE 1931 xy values: red, green, blue, white. Invalid when
/// the parameters don't describe one.
ColorSpace makeColorSpace(
    TransferKind transfer, std::span<const float> parameters [[clang::noescape]],
    std::span<const float> primaries [[clang::noescape]]) noexcept;

ColorSpace makeCalibratedRGB(std::span<const float> values [[clang::noescape]]) noexcept;

/// The color space of an ICC profile Skia can convert from: version 2 or 4,
/// three-channel RGB, of the Display or ColorSpace class. Invalid for any
/// other data.
ColorSpace makeColorSpaceFromICC(std::span<const uint8_t> profile [[clang::noescape]]) noexcept;

/// An immutable CPU-decoded image. It cannot be passed to a canvas; callers
/// must explicitly cross a recorder upload boundary to obtain an `Image`.
class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED RasterImage {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(RasterImage)
    RasterImage() noexcept;
    explicit RasterImage(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;
    int32_t width() const noexcept;
    int32_t height() const noexcept;
    /// Read the pixels as premultiplied sRGB, eight bits a channel: colours
    /// outside sRGB clamp to it.
    bool readPixelsRGBA(
        std::span<uint8_t> destination [[clang::noescape]], int32_t rowBytes) const noexcept;
    /// Whether the image holds half-float extended sRGB rather than eight-bit
    /// sRGB, or carries a gain map: a wide-gamut, HDR, or
    /// deeper-than-eight-bit source.
    bool isExtendedRange() const noexcept;
    /// Whether the image carries a gain map, which a canvas applies at its
    /// headroom when it draws the image.
    bool hasGainmap() const noexcept;
    /// Borrowed raster spans including the gain map and row padding.
    /// Returns zero if the storage cannot be inspected.
    uint64_t pixelStorageBytes() const noexcept;
    /// Read the base image's pixels as unpremultiplied extended sRGB floats, four a pixel,
    /// keeping colours outside sRGB as components beyond `0...1`.
    bool readPixelsExtendedSRGB(
        std::span<float> destination [[clang::noescape]], int32_t rowFloats) const noexcept;

private:
    friend struct GraphiteInternalAccess;
    std::shared_ptr<Impl> impl_;
};

enum class RasterDecodeStatus : uint8_t {
    success,
    unreadableInput,
    unsupportedFormat,
    invalidDimensions,
    limitExceeded,
    decodeFailure,
};

struct RasterDecodeResult {
    RasterImage image;
    RasterDecodeStatus status = RasterDecodeStatus::decodeFailure;

    bool isSuccess() const noexcept {
        return status == RasterDecodeStatus::success && image.isValid();
    }
};

struct EncodedImageMetadata {
    int32_t width = 0;
    int32_t height = 0;
    bool isVector = false;
    RasterDecodeStatus status = RasterDecodeStatus::decodeFailure;

    bool isSuccess() const noexcept {
        return status == RasterDecodeStatus::success;
    }
};

/// What a translucent image's color channels hold.
enum class ImageAlpha : uint8_t {
    /// The encoded color times alpha.
    premultiplied,
    /// The encoding of linear light times alpha.
    premultipliedLight,
    /// The color alone.
    straight,
    /// The color of an opaque picture, whatever the alpha channel holds.
    ignored,
};

/// A canvas-sampleable image. Graphite render paths only receive this type;
/// decoded CPU pixels use `RasterImage` until a recorder uploads them. This
/// remains lifetime-unsafe in Swift because it may wrap a Vulkan image whose
/// device and memory are owned outside this façade.
class Image {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(Image)
    explicit Image(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;
    int32_t width() const noexcept;
    int32_t height() const noexcept;
    /// Whether the image is half-float, holding colors beyond sRGB, or
    /// carries a gain map.
    bool isExtendedRange() const noexcept;
    /// Whether the image carries a gain map.
    bool hasGainmap() const noexcept;
    /// The same pixels read in `space`: no copy, a view whose draws convert
    /// from `space`. Invalid when either is.
    Image withColorSpace(const ColorSpace &space) const noexcept;
    /// The same pixels with their colors read as `alpha` says: no copy, a
    /// view whose draws multiply them as the rest of the picture is. An
    /// opaque image reads the same in every mode.
    Image withAlpha(ImageAlpha alpha) const noexcept;

private:
    friend struct GraphiteInternalAccess;
    std::shared_ptr<Impl> impl_;
};

/// An SkSL runtime-effect shader (the foreground-vibrancy material). Holds an
/// `sk_sp<SkShader>` privately; value-semantic and copyable for Swift. A shader
/// may retain a child `Image`, so it inherits that image's external Vulkan
/// lifetime contract and intentionally remains unsafe in Swift.
class Shader {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(Shader)
    explicit Shader(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;

private:
    friend struct GraphiteInternalAccess;
    std::shared_ptr<Impl> impl_;
};

/// How a gradient extends past its defined span.
enum class TileMode : int32_t {
    clamp = 0,
    repeatTile = 1,
    mirror = 2,
    decal = 3,
};

/// Build a gradient shader. `colors` and `stops` are parallel arrays; an empty
/// `stops` span distributes the colors evenly. Returned invalid when the color
/// span has fewer than two entries or a nonempty stop span has another size.
Shader makeLinearGradient(
    float x0, float y0, float x1, float y1,
    std::span<const Color> colors [[clang::noescape]],
    std::span<const float> stops [[clang::noescape]], TileMode tile) noexcept;
Shader makeRadialGradient(
    float centerX, float centerY, float radius,
    std::span<const Color> colors [[clang::noescape]],
    std::span<const float> stops [[clang::noescape]], TileMode tile) noexcept;
Shader makeSweepGradient(
    float centerX, float centerY, float startAngle, float endAngle,
    std::span<const Color> colors [[clang::noescape]],
    std::span<const float> stops [[clang::noescape]], TileMode tile) noexcept;

/// A path verb. Each verb consumes a fixed number of points from the parallel
/// point array: `move`/`line` one, `quad` two, `cubic` three, `close` none.
/// `arcTo` consumes three — the oval's origin, the oval's size, and
/// `(startAngle, sweepAngle)` in degrees. There is deliberately no `drawArc`
/// facade call: an arc is a path verb, so a spinner or a countdown ring is a
/// stroked path rather than a bespoke primitive.
enum class PathVerb : uint8_t {
    move = 0,
    line = 1,
    quad = 2,
    cubic = 3,
    arcTo = 4,
    close = 5,
};

/// An immutable geometry path. Holds an `SkPath` privately; value-semantic and
/// copyable for Swift, following the `Shader` pattern.
class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED Path {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(Path)
    explicit Path(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;

private:
    friend struct GraphiteInternalAccess;
    std::shared_ptr<Impl> impl_;
};

/// Build a path from a verb span plus a flat point span (two floats per point).
/// `evenOdd` selects the even-odd fill type
/// instead of winding. Returned invalid if the verbs consume more points than
/// were supplied — a malformed encoding fails loudly rather than drawing
/// partial geometry.
Path makePath(
    std::span<const uint8_t> verbs [[clang::noescape]],
    std::span<const float> points [[clang::noescape]], bool evenOdd) noexcept;

/// The image children a runtime effect samples, in the order its source
/// declares its `uniform shader`s. Each samples its image in pixel
/// coordinates, linearly or at the nearest pixel, clamped at its edges or
/// repeating.
class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED RuntimeChildren {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(RuntimeChildren)
    RuntimeChildren() noexcept;
    /// Append `image` as the next child.
    void addImage(const Image &image, bool linear, bool repeat) noexcept;

private:
    friend struct GraphiteInternalAccess;
    std::shared_ptr<Impl> impl_;
};

/// A compiled SkSL program. Compilation is the expensive half of building a
/// runtime-effect shader and does not depend on uniform values, so it is split
/// out and cached behind a handle: uniforms change every frame, the program
/// does not. Holds an `sk_sp<SkRuntimeEffect>` privately.
class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED RuntimeEffect {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(RuntimeEffect)
    explicit RuntimeEffect(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;

    /// Bind uniform floats in declaration order and produce a
    /// drawable shader. Invalid if the uniform byte size does not match.
    Shader makeShader(
        std::span<const float> uniforms [[clang::noescape]]) const noexcept;

    /// As `makeShader`, additionally binding `child` as the program's single
    /// child shader (declared `uniform shader …;`).
    Shader makeShaderWithImage(
        std::span<const float> uniforms [[clang::noescape]],
        const Image &child) const noexcept;

    /// As `makeShader`, binding `children` as the program's child shaders.
    /// Invalid unless they match its declared children in number.
    Shader makeShaderWithChildren(
        std::span<const float> uniforms [[clang::noescape]],
        const RuntimeChildren &children) const noexcept;

private:
    friend struct GraphiteInternalAccess;
    std::shared_ptr<Impl> impl_;
};

/// Compile an SkSL shader source. Returns an invalid effect if it fails to
/// compile. Compilation is GPU-independent, so this is verifiable headless.
RuntimeEffect makeRuntimeEffect(
    std::span<const uint8_t> sksl [[clang::noescape]]) noexcept;

/// Compile an SkSL shader source and bind float uniforms in
/// declaration order. Returns an invalid shader if the source fails to compile or
/// the uniform byte size does not match. Compilation is GPU-independent, so this
/// is verifiable headless.
Shader makeRuntimeShader(
    std::span<const uint8_t> sksl [[clang::noescape]],
    std::span<const float> uniforms [[clang::noescape]]) noexcept;

/// Like `makeRuntimeShader`, but binds `child` as the effect's single child
/// shader (declared `uniform shader …;`) — the foreground-vibrancy material
/// samples the backdrop content this way. Invalid if the source declares other
/// than exactly one child, fails to compile, or the uniform size mismatches.
Shader makeRuntimeShaderWithImage(
    std::span<const uint8_t> sksl [[clang::noescape]],
    std::span<const float> uniforms [[clang::noescape]], const Image &child) noexcept;

using TextLayoutBorrowBody =
    void (*)(uintptr_t picture, float width, void *bodyContext);
using TextLayoutBorrow =
    bool (*)(
        uint64_t handle,
        void *bodyContext,
        TextLayoutBorrowBody body);

enum class TextLayoutBorrowInstallStatus : uint8_t {
    installed,
    alreadyInstalled,
    conflictingProvider,
    missingProvider,
};

/// Install the synchronous owning borrow used by `Canvas::drawTextLayout`.
/// Reinstalling the same provider is idempotent; a different provider is
/// rejected. The provider must invoke `body` synchronously while it owns the
/// paragraph and must not retain `bodyContext`.
TextLayoutBorrowInstallStatus installTextLayoutBorrow(
    TextLayoutBorrow borrow) noexcept;
bool hasTextLayoutBorrow() noexcept;

/// A surface-backed canvas. Drawing commands are recorded into the surface's
/// recorder until the next recording snap. The shared surface keeps the Skia
/// objects alive, but not the externally owned Vulkan device, so this type
/// intentionally remains unsafe in Swift.
class Canvas {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(Canvas)
    explicit Canvas(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;
    void clear(Color color) const noexcept;

    // --- Save / clip stack ---
    void save() const noexcept;
    void restore() const noexcept;
    /// Begin a transparency layer bounded by `bounds` (whole canvas if
    /// `bounds.width <= 0`), composited at `alpha` on `restore`.
    void saveLayerAlpha(RectF bounds, float alpha) const noexcept;
    void clipRect(RectF rect, bool antialias) const noexcept;
    /// Filter the prior contents under the current clip, in local units.
    void blurBackdrop(float sigma, float opacity) const noexcept;
    void clipRRect(RectF rect, RRectRadii radii, bool antialias) const noexcept;
    void clipPath(const Path &path, bool antialias) const noexcept;
    /// Intersect with `path` after mapping it through `matrix`, without
    /// changing the canvas CTM. This preserves the resulting clip after a
    /// command-local transform has gone out of scope.
    void clipPathTransformed(
        const Path &path, std::span<const float> matrix [[clang::noescape]],
        bool antialias) const noexcept;

    // --- Transform ---
    /// Concatenate a row-major 3x3 matrix. `translate`/`scale`/`rotate` are all
    /// expressible through this, so the facade carries only the general form.
    void concat(std::span<const float> matrix [[clang::noescape]]) const noexcept;

    // --- Draws (Paint-carrying) ---
    void drawRect(RectF rect, Paint paint) const noexcept;
    void drawRRect(RectF rect, RRectRadii radii, Paint paint) const noexcept;
    /// Draw the layer visual-style primitive. The border is the area between the
    /// outer and inset inner rounded rectangles, partitioned into four edge
    /// regions so unequal widths and colors remain exact at the corners.
    void drawStyledRRect(StyledRRect style, float alpha) const noexcept;
    /// Draw the `src` region of `image` into `dst`, or nothing where `src` is
    /// empty. Honors the paint's alpha, blend mode, blur, and saturation.
    void drawImageRect(
        const Image &image, RectF src, RectF dst, Paint paint) const noexcept;
    /// Draw all of `image` into `dst`, as `drawImageRect` draws a region.
    void drawImage(const Image &image, RectF dst, Paint paint) const noexcept;
    /// Fill `rect` with a runtime-effect shader (vibrancy), modulated by the paint.
    void drawShaderRect(RectF rect, const Shader &shader, Paint paint) const noexcept;
    /// Fill or stroke `path` per the paint's style.
    void drawPath(const Path &path, Paint paint) const noexcept;
    /// Draw `path` with `shader` bound. Unifies gradients and SkSL effects —
    /// both are "a Shader bound to a draw".
    void drawPathWithShader(
        const Path &path, const Shader &shader, Paint paint) const noexcept;
    /// Paint the text-layout paragraph named by `handle` into `dst`. Painting
    /// occurs synchronously inside the owning borrow installed with
    /// `installTextLayoutBorrow`; the paragraph pointer never escapes the body.
    /// A zero or unknown handle is ignored. Renderer composition must install a
    /// provider before this method is reachable.
    /// Plain text takes its full foreground RGBA from color. Group opacity
    /// applies once after compositing all runs of either kind of paragraph.
    void drawTextLayout(uint64_t handle, RectF dst, Color color, bool overrideForeground,
                        float groupOpacity) const noexcept;
    /// Draw a short run of text in the platform's default typeface at `dst`'s
    /// origin, faded by `alpha` as `drawTextLayout` fades a layout: the glyph
    /// draws a frame's text makes, for warming their pipelines.
    void drawTextSample(RectF dst, Color color, float alpha) const noexcept;

    /// The display headroom, at least one, that images with a gain map draw
    /// at from here on: their SDR rendition at one, their full HDR one at
    /// their gain map's capacity or beyond.
    void setHeadroom(float headroom) const noexcept;

    void drawRect(RectF rect, Color color) const noexcept;
    void drawImage(const Image &image, RectF dst, float alpha) const noexcept;
    void drawRoundRect(RectF rect, float radius, Color color) const noexcept;

private:
    std::shared_ptr<Impl> impl_;
};

/// Make a raster RGBA8888 image from CPU pixels (tightly packed, premultiplied).
/// Returned invalid on a size/argument error.
RasterImage makeRasterImageRGBA(
    int32_t width, int32_t height,
    std::span<const uint8_t> pixels [[clang::noescape]]) noexcept;

/// The memory of one RGBA8888 image, tightly packed and premultiplied, for a
/// caller that produces the pixels itself. It is zeroed when allocated and
/// written in place, and `finish` makes it an image's pixels without copying
/// them.
class SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED RasterPixels {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(RasterPixels)
    RasterPixels() noexcept;
    explicit RasterPixels(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;
    /// The pixels: `width * height * 4` bytes, or none once finished or when
    /// invalid.
    std::span<uint8_t> bytes() noexcept [[clang::lifetimebound]];
    /// Move the pixels into an immutable image. Every copy of this value is
    /// invalid afterwards, so nothing can write to the image.
    RasterImage finish() noexcept;

private:
    std::shared_ptr<Impl> impl_;
};

/// Allocate the pixels of a `width` by `height` image. Returned invalid on a
/// size error or when the memory is unavailable.
RasterPixels makeRasterPixelsRGBA(int32_t width, int32_t height) noexcept;

/// Make a raster half-float RGBA image from CPU pixels: tightly packed IEEE
/// binary16 bits, opaque, in the working space. Lookup tables and threshold
/// maps take this form. Returned invalid on a size/argument error.
RasterImage makeRasterImageRGBAHalf(
    int32_t width, int32_t height,
    std::span<const uint16_t> pixels [[clang::noescape]]) noexcept;

/// Read intrinsic encoded-image metadata without allocating decoded pixels.
/// Bytes in memory are read where they are and not kept.
EncodedImageMetadata probeEncodedImageFileDescriptor(int32_t fileDescriptor) noexcept;
EncodedImageMetadata probeEncodedImageMemory(
    std::span<const uint8_t> bytes [[clang::noescape]]) noexcept;

/// Eagerly decode an encoded image file into CPU pixels inside the positive
/// target box. Aspect ratio is preserved and images are never enlarged.
/// Invalid input, unsupported formats, invalid bounds, resource-limit
/// violations, and decode failures are distinguished explicitly.
RasterDecodeResult decodeEncodedImageFileDescriptor(
    int32_t fileDescriptor, int32_t maxWidth, int32_t maxHeight) noexcept;

/// Eagerly decode encoded image bytes already in memory under the same bounds,
/// limits, and typed-result contract as the file entry point. The bytes are
/// read where they are and not kept: the image owns its decoded pixels.
RasterDecodeResult decodeEncodedImageMemory(
    std::span<const uint8_t> bytes [[clang::noescape]],
    int32_t maxWidth, int32_t maxHeight) noexcept;

#if defined(__APPLE__)
/// A value of a borrowed `id<MTLEvent>`, which orders a submission against
/// other queues of its device. A wait holds the submission's GPU work back
/// until the event reaches `value`. A signal moves the event there once that
/// work is done.
struct MetalEventPoint {
    const void *event = nullptr;  // id<MTLEvent> (borrowed), or null for none
    uint64_t value = 0;
};

/// A borrowed `id<MTLTexture>` to wrap as a Graphite image or render target. The
/// façade never retains it: the owner keeps the texture alive for as long as a
/// wrapping `Image` or `Surface` is in use.
struct MetalTextureDescriptor {
    const void *texture = nullptr;  // id<MTLTexture> (borrowed)
    int32_t width = 0;
    int32_t height = 0;
    uint64_t pixelFormat = 0;       // MTLPixelFormat
    bool hasAlpha = true;           // premultiplied RGBA vs opaque
};
#else
/// A borrowed Vulkan image to wrap as a Graphite-sampleable `Image` (an imported
/// client DMA-BUF or a compositor render texture). The façade never owns the
/// image or its memory — the Swift `VkOwned` owner outlives the wrap. Mirrors
/// the fields `BackendTextures::MakeVulkan` + `VulkanTextureInfo` require.
struct VulkanImageDescriptor {
    void *image = nullptr;          // VkImage (borrowed)
    void *memory = nullptr;         // VkDeviceMemory (borrow semantics; may be null for RTs)
    uint64_t allocSize = 0;         // bound memory size (0 → indeterminate / borrowed)
    uint32_t format = 0;            // VkFormat
    int32_t width = 0;
    int32_t height = 0;
    uint32_t imageTiling = 0;       // VkImageTiling
    uint32_t imageLayout = 0;       // current VkImageLayout
    uint32_t imageUsageFlags = 0;   // VkImageUsageFlags
    uint32_t sampleCount = 1;       // VkSampleCountFlagBits (1 for scanout/imports)
    // An image wrapped as VK_QUEUE_FAMILY_FOREIGN_EXT is lent: each
    // submission that samples it acquires it and returns it in GENERAL.
    uint32_t queueFamilyIndex = 0;
    bool hasAlpha = true;           // premultiplied RGBA vs opaque
    bool alphaUndefined = false;    // the alpha byte holds nothing (XRGB): sample RGB1
    // How a sampled image of a YCbCr format decodes to R'G'B'. An RGB
    // format's model is VK_SAMPLER_YCBCR_MODEL_CONVERSION_RGB_IDENTITY.
    uint32_t ycbcrModel = 0;        // VkSamplerYcbcrModelConversion
    uint32_t ycbcrRange = 0;        // VkSamplerYcbcrRange
    uint32_t xChromaOffset = 0;     // VkChromaLocation
    uint32_t yChromaOffset = 0;     // VkChromaLocation
    uint32_t chromaFilter = 0;      // VkFilter
    uint32_t formatFeatures = 0;    // the image's VkFormatFeatureFlags
};

/// What Graphite takes the layout of one borrowed Vulkan image for. Everything
/// that draws into the image or samples it through one surface shares this,
/// after the surface is gone too.
class VulkanImageLayout {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(VulkanImageLayout)
    explicit VulkanImageLayout(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;
    /// The `VkImageLayout` that the last submission leaves it in. A recording
    /// counts once it is submitted.
    uint32_t current() const noexcept;
    /// Others changed the layout, by work that the queue has already taken.
    void set(uint32_t layout) const noexcept;

private:
    std::shared_ptr<Impl> impl_;
};
#endif

class Surface {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(Surface)
    explicit Surface(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;
    int32_t width() const noexcept;
    int32_t height() const noexcept;
    Canvas getCanvas() const noexcept;
    Image snapshotImage() const noexcept;
    /// Graphite only. Record all reads before writing the surface again.
    /// Use imageCopy for independent pixels. Do not mix this pair with
    /// snapshotImage on the same surface.
    ///
    /// The view outlives the surface. Every recording looks through all open
    /// surfaces for something to draw, so let go of one that is drawn.
    Image imageView() const noexcept;
    Image imageCopy() const noexcept;
    Image imageCopy(int32_t x, int32_t y, int32_t width, int32_t height) const noexcept;
    /// Replace all of the surface with the pixels of `image`, which has its
    /// size and no gain map. A Graphite recorder uploads them, in order with
    /// what is drawn, and has read them when this returns. Returns false when
    /// nothing was recorded.
    bool write(const RasterImage &image) const noexcept;
    /// Read the surface's pixels as tightly-packed (or `rowBytes`-strided)
    /// RGBA8888 premultiplied. Valid for CPU raster surfaces; a GPU-backed
    /// surface uses `GraphiteContext::beginSurfaceReadbackRGBA` instead.
    bool readPixelsRGBA(
        std::span<uint8_t> destination [[clang::noescape]], int32_t rowBytes) const noexcept;
#if !defined(__APPLE__)
    /// The layout of the Vulkan image it wraps. Invalid for a surface that
    /// wraps none.
    VulkanImageLayout vulkanLayout() const noexcept;
#endif

private:
    friend struct GraphiteInternalAccess;
    std::shared_ptr<Impl> impl_;
};

/// Make a CPU raster render target. Needs no Graphite context or GPU, so the
/// drawing façade — paths, strokes, gradients, blend modes — is verifiable
/// headless, the same property `makeRuntimeShader` already has.
Surface makeRasterSurface(int32_t width, int32_t height) noexcept;

/// Named frame destinations. A pass can also write a backend-owned image.
enum class FrameAttachment : uint32_t {
    unknown, composition, target, pointerBlend, retained
};

/// An immutable recorded sequence of GPU work, produced by `Recorder::snap`.
class Recording {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(Recording)
    explicit Recording(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;
    /// Associate an encoded destination with this recording before insertion.
    /// The resource number identifies a surface lifetime within the process.
    uint64_t bindAttachment(FrameAttachment role, const Surface &surface) const noexcept;

private:
    friend struct GraphiteInternalAccess;
    std::shared_ptr<Impl> impl_;
};

/// One asynchronous GPU surface readback. The Graphite context owns the GPU
/// work; this value keeps the callback result alive until Swift consumes it.
class SurfaceReadback {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(SurfaceReadback)
    explicit SurfaceReadback(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;
    bool isComplete() const noexcept;
    /// Immutable after completion. The last row ends at its last pixel.
    size_t rowBytes() const noexcept;
    std::span<const uint8_t> rows() const noexcept [[clang::lifetimebound]];
    Status copyPixels(
        std::span<uint8_t> destination [[clang::noescape]], int32_t rowBytes) const noexcept;

private:
    std::shared_ptr<Impl> impl_;
};

/// The colors a surface holds, both in the extended sRGB working space.
enum class SurfaceRange : int32_t {
    /// 8-bit sRGB: colors inside the sRGB gamut, at SDR brightness.
    standard = 0,
    /// Half-float extended sRGB: wide-gamut colors and brightness above SDR
    /// white, as negative or above-one components.
    extended = 1,
};

/// The color types an output scans out of.
enum class ScanoutColorType : int32_t {
    bgra8 = 0,
    rgba8 = 1,
    bgra1010102 = 2,
    rgba1010102 = 3,
    rgbaF16 = 4,
};

/// Records drawing into surfaces and snaps the result into a Recording.
class Recorder {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(Recorder)
    explicit Recorder(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;
    /// The longest side a texture can have. One within it that cannot be made
    /// found no memory.
    int32_t maxTextureSize() const noexcept;
#if defined(__linux__) && !defined(__ANDROID__)
    /// Prime common narrow blur targets on the context owner before recording.
    /// A miss leaves normal on-demand allocation available.
    bool warmBackdropScratch() const noexcept;
#endif
    /// A render-target surface holding `range`'s colors.
    Surface makeOffscreenSurface(int32_t width, int32_t height, SurfaceRange range) const noexcept;
    /// A render-target surface in a scanout color type, as an output's
    /// surface is. Invalid where the backend cannot render to it.
    Surface makeOffscreenSurface(
        int32_t width, int32_t height, ScanoutColorType colorType) const noexcept;
    /// Copy a CPU/lazy image into a Graphite-backed texture owned by this
    /// recorder. The upload is ordered before later draws in the same recording.
    /// Returned invalid when `image` is invalid or the texture cannot be made.
    Image makeTextureImage(const RasterImage &image) const noexcept;
#if defined(__APPLE__)
    /// Wrap a borrowed Metal texture as a sampleable `Image`. Invalid on an
    /// unusable descriptor.
    Image wrapBackendImage(const MetalTextureDescriptor &descriptor) const noexcept;
    /// Wrap a borrowed Metal texture as a render-target `Surface`. Invalid if
    /// the texture is not render-target usable or its format is unsupported.
    Surface wrapBackendSurface(const MetalTextureDescriptor &descriptor) const noexcept;
#else
    /// Wrap a borrowed Vulkan image as a sampleable `Image` (DMA-BUF import /
    /// compositor render texture). Invalid on an unusable descriptor.
    Image wrapBackendImage(const VulkanImageDescriptor &descriptor) const noexcept;
    /// Wrap a borrowed Vulkan image as a render-target `Surface` — the GBM scanout
    /// BO the compositor composites into and KMS flips. Invalid if the
    /// descriptor lacks `VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT`.
    ///
    /// `owner` is a retained reference to whoever keeps the image and its
    /// memory. This takes it on every path, and passes it to `releaseOwner`
    /// once no surface, recording or command buffer uses the image, whether it
    /// was ever submitted or not. Null for an image that outlives all of them.
    Surface wrapBackendSurface(const VulkanImageDescriptor &descriptor, void *owner,
                               void (*releaseOwner)(void *)) const noexcept;
#if defined(_WIN32)
    /// Wrap a shared texture as a render-target `Surface`, which keeps it
    /// alive. What the surface records is submitted during the texture's
    /// access. Invalid when the texture was imported by another Dawn device
    /// than the recorder's, or retired.
    Surface wrapSharedSurface(const DawnSharedTexture &texture) const noexcept;
    /// Wrap a shared texture as a premultiplied image in the working color
    /// space, to draw during one of Graphite's turns. Invalid when the
    /// texture was retired or another device imported it.
    Image wrapSharedImage(const DawnSharedTexture &texture) const noexcept;
#endif
#endif
    Recording snapRecording() const noexcept;
    /// Let go of the textures and buffers the recorder keeps for reuse. What
    /// is recorded and not yet snapped keeps those it uses.
    void freeUnusedResources() const noexcept;

private:
    friend struct GraphiteInternalAccess;
    std::shared_ptr<Impl> impl_;
};

#if defined(_WIN32)
/// What Dawn asked of a device's pipeline cache since the device was made.
struct DawnPipelineCacheUse {
    /// Compiled shaders and pipelines the cache held.
    uint64_t found = 0;
    /// Those it did not hold, which Dawn compiled.
    uint64_t missed = 0;
    /// Those Dawn gave it to keep.
    uint64_t stored = 0;
};

/// A Dawn device on one D3D12 adapter, through which Graphite draws on
/// D3D12. Its D3D12 device is the one D3D12 drawing beside Graphite
/// borrows, so the two share resources. Every Graphite context made on it
/// keeps it alive.
class DawnDevice {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(DawnDevice)
    explicit DawnDevice(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;
    /// Let go of the device, which leaves this value invalid. The device
    /// goes with its last user.
    void reset() noexcept;
    /// The device's `ID3D12Device`, borrowed for as long as this value
    /// lives.
    void *d3d12Device() const noexcept;
    /// Whether the device is lost: the driver lost it, or `loseDevice` did.
    bool isLost() const noexcept;
    /// Lose the device as the driver would. A fault fixture calls it;
    /// nothing else does.
    void loseDevice() const noexcept;
    /// Block until every submission has completed, or the device is lost.
    void waitForIdle() const noexcept;
    /// The errors Dawn's validation reported since the last call, which no
    /// error scope caught.
    std::vector<std::string> takeErrors() const noexcept;
    DawnPipelineCacheUse pipelineCacheUse() const noexcept;
    /// GPU memory Dawn's allocator holds for the device's textures and
    /// buffers, in bytes.
    uint64_t allocatedBytes() const noexcept;
    /// Import `resource`, an `ID3D12Resource` of this device's
    /// `ID3D12Device`, for Graphite to draw to in turns with its owner. It
    /// must be a single-sampled BGRA8 render target with one level that
    /// allows simultaneous access. Invalid for any other resource, one of
    /// another device, or on a lost device: Dawn would lose the device over
    /// some of these, so none reaches it.
    DawnSharedTexture importTexture(void *resource) const noexcept;

private:
    friend struct GraphiteInternalAccess;
    std::shared_ptr<Impl> impl_;
};

/// A value of an `ID3D12Fence`, which work on one queue signals and work on
/// another waits for.
struct DawnFencePoint {
    /// Borrowed from whoever reports the point.
    void *fence = nullptr;
    uint64_t value = 0;
};

/// How Graphite's turn on a shared texture ended.
struct DawnAccessEnd {
    /// Whether the texture holds what was drawn before and during the turn.
    /// False when the device was lost, which leaves its contents undefined.
    bool intact = false;
    /// What the next work on the texture waits for, submitted already. The
    /// fences are borrowed while the device lives.
    std::vector<DawnFencePoint> waits;
};

/// A D3D12 texture Graphite and its owner take turns drawing to. Graphite's
/// turn is an access: `beginAccess`, any submissions that draw to the
/// texture, `endAccess`.
class DawnSharedTexture {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(DawnSharedTexture)
    explicit DawnSharedTexture(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;
    /// Begin Graphite's turn. The GPU starts it once `after`, the owner's
    /// last work on the texture, has completed; the CPU does not wait. False,
    /// with nothing begun, when a turn is open, the texture was retired, the
    /// device is lost, or the fence is not of its `ID3D12Device`.
    bool beginAccess(DawnFencePoint after) const noexcept;
    /// End Graphite's turn, which submits what it drew. A turn that drew
    /// nothing answers with what it waited for.
    DawnAccessEnd endAccess() const noexcept;
    /// Refuse every later turn: the owner replaced the texture. An open turn
    /// ends as usual.
    void retire() const noexcept;

private:
    friend struct GraphiteInternalAccess;
    std::shared_ptr<Impl> impl_;
};

/// Create a Dawn device on the highest-performance hardware D3D12 adapter,
/// never a software rasterizer, with validation, compiling shaders with
/// FXC: no DXC ships with a Nucleus program. Invalid when no such adapter
/// is present or Dawn cannot use it.
///
/// `pipelineCachePath` is the file the device loads its compiled shaders and
/// pipelines from, and `GraphiteContext::syncPipelineData` stores them to.
/// Its directory must exist. Null keeps nothing across devices. Read during
/// the call only.
DawnDevice makeDawnDevice(const char *pipelineCachePath) noexcept;
#endif

/// One render pass of a submission: the area it covered and how long the GPU
/// spent on it once the pass before it was done.
struct RenderPassTime {
    uint64_t context = 0;
    uint64_t recording = 0;
    uint64_t serial = 0;
    uint32_t pass = 0;
    uint32_t width = 0;
    uint32_t height = 0;
    uint64_t elapsedNs = 0;
    FrameAttachment attachment = FrameAttachment::unknown;
    uint64_t resource = 0;
};

/// The Graphite context bound to a borrowed render device: a Swift-owned
/// Vulkan device, a Metal device, or on Windows a Dawn device. Owns Skia's
/// state for the device and never destroys the device.
class GraphiteContext {
public:
    struct Impl;
    NUCLEUS_SKIA_OWNED_VALUE(GraphiteContext)
    explicit GraphiteContext(std::shared_ptr<Impl> impl) noexcept;
    bool isValid() const noexcept;
    /// Let go of the context, which leaves this value invalid. The context
    /// goes with its last user.
    void reset() noexcept;
    Recorder makeRecorder() const noexcept;
    /// A recorder whose recordings only warm the pipeline cache: their compiles
    /// are not counted by `onDemandPipelineCount`. Made on the context's
    /// thread; it may then record and snap on any one thread.
    Recorder makePipelineWarmupRecorder() const noexcept;
    /// Pipelines Graphite compiled for recordings other than a warm-up
    /// recorder's since the context was created: each is a compile some
    /// recording's snap waited on.
    uint64_t onDemandPipelineCount() const noexcept;
    /// Pipelines warm-up recorders compiled since the context was created.
    uint64_t warmedPipelineCount() const noexcept;
    /// The labels of the pipelines `onDemandPipelineCount` counted since the
    /// last call, at most 256 of them.
    std::vector<std::string> takeOnDemandPipelineLabels() const noexcept;
    /// Bytes of pipeline cache the context loaded from its pipeline cache
    /// file when it was created; 0 when it has none or the file was empty.
    uint64_t loadedPipelineCacheBytes() const noexcept;
    /// Store the pipeline cache to the context's pipeline cache file when it
    /// changed since the last store. Does nothing for a context without one,
    /// or on a backend that keeps no pipeline cache data. On the context's
    /// thread.
    void syncPipelineData() const noexcept;
    /// Let go of the textures and buffers the context keeps for reuse and no
    /// submission still uses. On the context's thread.
    void freeUnusedResources() const noexcept;
#if !defined(__APPLE__)
    /// A borrowed `VkSemaphore`'s handle bits. Spelled `unsigned long long`
    /// because Swift imports that as `UInt64` on every platform, where a
    /// span of `uintptr_t` would import as `UInt` on Linux and `UInt64` on
    /// Windows.
    using SemaphoreHandle = unsigned long long;
    /// Insert exactly one recording, signal the borrowed Vulkan binary
    /// semaphore, and submit without waiting on the CPU. The Linux DRM backend
    /// exports that semaphore as a sync_file for KMS IN_FENCE_FD.
    SubmissionResult submitWithSemaphores(
        const Recording &recording,
        std::span<const SemaphoreHandle> waitSemaphores [[clang::noescape]],
        SemaphoreHandle signalSemaphore,
        uint64_t submissionSerial, bool requestGpuTiming) const noexcept;
    /// Submit a recording that renders into `targetSurface` and hand its image
    /// on: the GPU work waits on `waitSemaphores`, transitions the image to
    /// `finalLayout` (a raw `VkImageLayout`) on `queueFamily`, and signals
    /// `signalSemaphore` when done. A swapchain image ends in
    /// `VK_IMAGE_LAYOUT_PRESENT_SRC_KHR` for `vkQueuePresentKHR`; an image a
    /// copy reads next ends in `VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL`. Does NOT
    /// sync to the CPU: whatever consumes the image orders against
    /// `signalSemaphore`. The semaphore args are opaque `VkSemaphore` handle bit
    /// patterns (zero skips the signal). Returns ok on success.
    SubmissionResult submitTransitioningTarget(
        const Surface &targetSurface, const Recording &recording,
        std::span<const SemaphoreHandle> waitSemaphores [[clang::noescape]],
        SemaphoreHandle signalSemaphore, uint32_t finalLayout, uint32_t queueFamily,
        uint64_t submissionSerial, bool requestGpuTiming) const noexcept;
#endif
#if defined(__APPLE__)
    /// Insert exactly one recording whose GPU work first waits on every event in
    /// `waits` and then signals `signal`, and submit without waiting on the CPU.
    /// The events are borrowed for the call; Graphite retains what its command
    /// buffer still needs.
    SubmissionResult submitWithEvents(
        const Recording &recording,
        std::span<const MetalEventPoint> waits [[clang::noescape]],
        MetalEventPoint signal, uint64_t submissionSerial) const noexcept;
#endif
    /// Submit ordinary Graphite work without a CPU wait. Completion advances the
    /// same monotonically increasing serial observed by
    /// `pollCompletedSubmissionSerial`. With `requestGpuTiming` it also
    /// reports what `takeCompletedSubmissionGpuElapsedNs` reads.
    SubmissionResult submitAsync(
        const Recording &recording, uint64_t submissionSerial,
        bool requestGpuTiming) const noexcept;
    SubmissionResult submitAsync(
        const Recording &recording, uint64_t submissionSerial) const noexcept {
        return submitAsync(recording, submissionSerial, false);
    }
    /// Make the next insertion of any submission fail with `status` instead of
    /// inserting its recording, through Skia's own simulated-status path, as a
    /// failing context would. A fault fixture arms it; nothing else does.
    void failNextInsertion(RecordingInsertStatus status) const noexcept {
        failInsertion(status, 0);
    }
    /// `failNextInsertion` for the insertion after the next `passing` ones.
    void failInsertion(RecordingInsertStatus status, uint32_t passing) const noexcept;
    /// Whether the render device is lost: the driver reported it to Skia, or
    /// a fault fixture lost it. Every later submission fails with
    /// `deviceLost`, and its completion reports failure.
    bool isDeviceLost() const noexcept;
    /// Lose the render device as the driver would, from the next submission
    /// on. A fault fixture calls it; nothing else does.
    void loseDevice() const noexcept;
    /// Start a nonblocking readback. The context owner calls
    /// `pollCompletedSubmissionSerial` until the returned readback completes.
    SurfaceReadback beginSurfaceReadbackRGBA(const Surface &surface) const noexcept;
    SurfaceReadback beginSurfaceReadbackBGRA(const Surface &surface) const noexcept;
    /// Read one checked surface sub-rectangle without allocating or transferring
    /// the rest of the render target.
    SurfaceReadback beginSurfaceReadbackBGRARegion(
        const Surface &surface, int32_t x, int32_t y,
        int32_t width, int32_t height) const noexcept;
    /// Poll internal submission fences without waiting and return the greatest
    /// serial whose GPU-finished callback has completed.
    uint64_t pollCompletedSubmissionSerial() const noexcept;
    /// Poll completion and consume the Vulkan timestamp-query duration for exactly
    /// `submissionSerial`. Returns zero when that submission has not completed or
    /// elapsed-time queries are unavailable. Consumption is exact-keyed because
    /// different outputs may deliver pageflips out of submission-serial order.
    uint64_t takeCompletedSubmissionGpuElapsedNs(uint64_t submissionSerial) const noexcept;
    /// Time each render pass of every later submission that requests GPU
    /// timing. False when the backend or its queue cannot. The timestamps add
    /// commands around each pass, so only a process that traces asks.
    bool timeRenderPasses() const noexcept;
    /// Add command-buffer labels for a capture. Requires an instance with
    /// VK_EXT_debug_utils enabled. Does not request timestamp queries.
    bool labelRenderPasses() const noexcept;
    bool observesRenderPasses() const noexcept;
    /// Process-local identity shared by captures and submission reports, on
    /// every backend. A context that replaces this one has another.
    uint64_t contextID() const noexcept;
    /// Write the passes of `submissionSerial`, in the order they were drawn,
    /// to `destination` and return how many there were: more than it holds
    /// when it is too short, and zero when they were not timed. Read them
    /// before `takeCompletedSubmissionGpuElapsedNs`, which forgets the
    /// submission.
    size_t completedSubmissionPassTimes(
        uint64_t submissionSerial,
        std::span<RenderPassTime> destination [[clang::noescape]]) const noexcept;
    size_t completedSubmissionTimingCount() const noexcept;
    uint64_t droppedSubmissionTimingCount() const noexcept;
    uint64_t submissionCallbackCount() const noexcept;
    uint64_t successfulSubmissionCallbackCount() const noexcept;
    uint64_t failedSubmissionCallbackCount() const noexcept;
private:
    std::shared_ptr<Impl> impl_;
};

#if defined(__APPLE__)
/// Create a Graphite context over the Metal device and queue. The returned
/// context is invalid (`isValid() == false`) if creation failed; no exception
/// is thrown.
GraphiteContext makeGraphiteMetalContext(
    const MetalContextDescriptor &descriptor) noexcept;
#else
/// Create a Graphite context over the borrowed Vulkan handles. The returned
/// context is invalid (`isValid() == false`) if creation failed; no exception
/// is thrown.
GraphiteContext makeGraphiteVulkanContext(
    const VulkanContextDescriptor &descriptor) noexcept;
#endif
#if defined(_WIN32)
/// Create a Graphite context that draws through `device`, which it keeps
/// alive. Invalid if creation failed or the device is lost.
GraphiteContext makeGraphiteDawnContext(const DawnDevice &device) noexcept;
#endif

#undef NUCLEUS_SKIA_OWNED_VALUE

}  // namespace nucleus::skia
