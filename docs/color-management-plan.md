# Color management plan

Status: complete. Its rules live in the
[runtime architecture](nucleus-runtime-architecture.md#output-color) and the
[graphics contract](nucleus-ui-graphics-contract.md#color-gradients-and-compositing).
Phase 6's comparison under KWin, and a fullscreen Nucleus application's
direct scanout on the seat tier, have not run; the runtime architecture's
verification boundary records both.

## Invariant

Every color Nucleus handles is tagged, converted exactly once, and quantized
once, at the edge of the display:

- **Tagged.** Every color, image, surface, and client buffer carries the color
  space it is encoded in. Untagged means sRGB, stated explicitly, never left to
  a library's "unmanaged" default.
- **One working space.** Rendering and composition happen in *extended sRGB*:
  sRGB primaries and the sRGB transfer function, extended sign-symmetrically
  beyond `0...1`. Colors outside the sRGB gamut are negative or above one;
  brightness above SDR white is above one. Blending happens on these encoded
  values, so translucent UI, text, shadows, and gradients look on an sRGB
  display exactly as they do today and as they do on a Mac.
- **One conversion per output.** Each output carries a characterized color
  state: primaries, white point, transfer function, luminance range, and bit
  depth. A single final pass converts the working space into that state,
  applies the night-light adaptation and any gamma-control ramp, dithers, and
  quantizes into the scanout buffer. Nothing else on the path changes colors.
- **Exact or excluded.** A buffer bypasses composition (direct scanout) only
  when its color state equals the output's, or when the output's per-plane
  KMS color pipeline is programmed to perform the same conversion.

This is the macOS model, as it shows on desktop monitors: ColorSync converts
every window from its own color space into each display's profile, AppKit
colors and images carry color spaces, extended sRGB carries wide-gamut and EDR
values, and the WindowServer drives ten-bit links and dithers.

## State today

- **Unmanaged composition.** Skia wraps the compositor's scanout target and
  every client buffer with a null color space
  (`core/swift/Sources/NucleusSkiaGraphite/cxx/Graphite.cpp`, the
  `WrapBackendTexture` and `WrapTexture` calls). Skia performs no conversion:
  sRGB-encoded values go to the panel as they are, whatever the panel's
  gamut. On a wide-gamut monitor all content is oversaturated.
- **No display characterization.** Nothing reads EDID chromaticity, white
  point, gamma, or HDR metadata, and there is no ICC profile support.
- **sRGB-only content model.** `NucleusTypes.Color` has no color space and
  clamps every channel to `0...1`. Image decoding forces 8-bit sRGB, so an
  embedded Display P3 or other ICC profile is converted down and clipped. The
  graphics contract states that Nucleus exposes no color spaces.
- **sRGB-only hosts.** The macOS host's `CAMetalLayer` is `bgra8Unorm` in sRGB
  (`core/platform-macos/Sources/NucleusMacHost/MetalLayerPresenter.swift`). The
  Vulkan swapchain presenter picks `B8G8R8A8_UNORM` with
  `SRGB_NONLINEAR`.
- **8-bit scanout without dither.** `scanoutFormatPreference` takes
  `XRGB8888` ahead of `ABGR2101010`
  (`compositor/compositor-core/Sources/NucleusCompositorRendererLinux/drm/DrmFormats.swift`).
  Nothing sets the connector's `max bpc`, and nothing dithers, so gradients,
  blurs, and dark UI band.
- **No client color management.** `wp_color_manager_v1` and
  `wp_color_representation_v1` have generated bindings in `swift-wayland` and
  no server implementation. Every client buffer is treated as sRGB.
- **No HDR.** No `HDR_OUTPUT_METADATA`, no connector `Colorspace`, no PQ or
  HLG, no reference white or headroom.
- **Legacy KMS color state.** The output sets full-range RGB (connector
  Broadcast RGB and plane `COLOR_RANGE`), clears `DEGAMMA_LUT` and `CTM`, and
  carries `wlr-gamma-control` ramps in the CRTC `GAMMA_LUT`
  (`drm/DrmColorCursor.swift`, `NucleusCompositorWaylandRuntime/Gamma.swift`).
- **Direct scanout ignores color.** Eligibility in `drm/DrmScanout.swift`
  checks format, modifier, and geometry only.

What is right today stays: decoded images are explicitly sRGB, image
downscaling filters in linear FP16, full-range output is forced, and the
encoded-space blending recorded in [DRM color debugging](drm-color-debugging.md)
becomes the working space's defined blending rule rather than an accident of
unmanaged surfaces.

## Design

### Why extended sRGB

The working space decides how blending looks and what values can be
represented. Extended sRGB is the one choice that keeps today's appearance
and represents everything:

- Blending on sRGB-encoded values is how every sRGB desktop, and macOS for
  ordinary UI, composes translucency, anti-aliased text, and shadows. Linear
  blending makes translucent UI lighter and text thinner; switching to it
  would be a visible redesign, not a correctness fix.
- Extended range represents Display P3, Rec. 2020, and HDR headroom without a
  second working space. Apple's EDR uses the same encoding.
- One working space for every output means a window looks the same, and
  composites the same, on mixed monitors. Moving a window between a P3 and an
  sRGB monitor re-renders nothing; only each output's final pass differs.
- Screen capture reads one well-defined space.

Linear-light operations that need physical correctness keep using linear
intermediates explicitly, as image downscaling already does: resampling, and
the Gaussian blur of backdrop materials. Each such operation names its
intermediate in the graphics contract.

### Precision

The compositor composes into an `RGBA16F` target. 8-bit targets cannot carry
extended range, and the final pass needs headroom to dither. The final pass
writes only the damaged region, so its bandwidth follows damage, not
resolution.

An application scene's backing store is 8-bit sRGB while its content is
entirely sRGB and within SDR, and `RGBA16F` extended sRGB once it contains a
wide-gamut color, a wide-gamut or HDR image, or an EDR value. The render model
tracks this per scene, as Core Animation chooses a layer's `contentsFormat`
from its content. Most windows stay 8-bit.

### The output's color state

`OutputColorState` is part of the output topology plan's `OutputState` value,
per output generation:

- primaries and white point, as CIE 1931 xy chromaticities;
- the transfer function: a parametric curve (sRGB, gamma, PQ, HLG) or a
  sampled tone response curve;
- the luminance range: minimum, SDR reference white, and maximum;
- the link's bit depth;
- the source: EDID, an ICC profile, or the sRGB default.

EDID and DisplayID parsing uses `libdisplay-info`, the parser wlroots, Weston,
and KWin share; it reads the base block's chromaticities and gamma, CTA-861
colorimetry, and HDR static metadata. ICC profiles parse through Little CMS
(`lcms2`). Both are declared system packages of the Linux role. An output with
no usable data is sRGB, with the sRGB transfer function, at 80 nits: what an
uncharacterized desktop monitor is built to show, and the state under which the
final pass for sRGB content is the identity. An EDID's primaries characterize
its display with the power law its gamma byte reports, or the sRGB transfer
function when it reports none.

The configuration names an ICC profile per output, by connector or by make,
model, and serial, and overrides EDID. A calibrated profile is the only way to
match a Mac's display rendering on a monitor whose EDID is wrong, which is
common.

### The final pass

One shader per output, run after composition over the frame the scanout
buffer receives:

1. Decode extended sRGB to linear, sign-preserving.
2. Convert primaries with a 3×3 matrix to the output's primaries, with
   Bradford chromatic adaptation when the white points differ. Night light
   folds in here as an adaptation to a lower color temperature, applied in
   linear light, not as a gamma ramp.
3. Map luminance: SDR outputs clip negatives to zero and divide a color
   above one by its largest component, which keeps its hue and leaves every
   color inside the display untouched, so an sRGB display's pass is an
   identity; HDR outputs map one to reference white and tone-map headroom
   beyond the display's maximum with the BT.2390 EETF.
4. Encode with the output's transfer function: a parametric curve, or a 1D LUT
   from the ICC tone response curve. A LUT-based ICC profile instead bakes
   steps 2 to 4 into a 33³ 3D LUT, which the shader samples tetrahedrally.
5. Apply any `wlr-gamma-control` ramp as a per-channel 1D LUT. The protocol
   gives clients the final ramp; it stays the last color stage.
6. Dither with blue noise to the scanout depth, ten-bit included, and
   quantize. The noise is a 64 × 64 void-and-cluster pattern, offset per
   channel so the channels' errors do not line up.

The CRTC's legacy `DEGAMMA_LUT`, `CTM`, and `GAMMA_LUT` stay identity: one
conversion in one place keeps capture, the composited path, and the scanout
path in agreement. Phase 8 offloads the pass to the per-plane pipeline where
the kernel offers one that can express it.

### Scanout depth

The scanout format follows the link: `ABGR2101010` when the primary plane
and renderer share it and the link carries ten bits, eight-bit otherwise. A
connector with `max bpc` has it set to its maximum, and the driver lowers the
link depth when bandwidth requires it. A connector without the property, as
on NVIDIA's driver, leaves the depth to its driver, which reduces a deeper
buffer with its own dithering, so ten bits are scanned out. Every depth is
dithered.

### Clients

- **Nucleus applications** tag their surfaces: `wp_color_manager_v1` on
  Wayland, and the `CAMetalLayer` color space and pixel format on macOS. On
  Wayland a scene is sRGB primaries with the IEC 61966-2-1 curve, which an
  `RGBA16F` scene extends sign-symmetrically beyond `0...1`; macOS describes
  that as `extendedSRGB` with `wantsExtendedDynamicRangeContent`. When the
  compositor prefers a display's SDR space for a surface, the application
  renders through its own final pass into that space and declares the
  preferred description, so the compositor shows its buffer unconverted.
- **Other Wayland clients** declare their content with
  `wp_color_manager_v1`: parametric descriptions (named primaries and
  transfer functions, mastering metadata) and ICC files. A surface without a
  description is sRGB. The compositor tells clients each output's description
  and a surface's preferred description, so clients that can render directly
  in the display's space do.
- **`wp_color_representation_v1`** carries alpha mode, matrix coefficients,
  and range for YUV buffers, alongside the GPU driver plan's planar import.

### Capture

Screen capture reads the composition, before the final pass, and converts
the working space into the capture buffer's space: sRGB for 8-bit formats,
extended sRGB for `ABGR16161616F`. A capture of a directly scanned-out
frame copies the client's buffer, which is sRGB until Phase 6. A capture is
reproducible on another machine; capturing the output's encoded scanout
values would make it depend on this monitor's profile.

## Phase 1 — Tagged color vocabulary (complete)

`NucleusTypes.ColorSpace` is parametric: primaries and a transfer function,
with `sRGB`, `displayP3`, `extendedSRGB`, `extendedLinearSRGB`, and `rec2020`.
Conversion matrices derive from each space's chromaticities and the D65
white, and transfer functions extend sign-symmetrically. `Color` takes a
color space, clamps only in a bounded space, and stores extended sRGB, so the
render model and its wire format carry one representation and no tags. ICC
profiles describe outputs, and Phase 4 reads them; content colors need none.

Image decoding converts into the working space once: an untagged or sRGB
source stays 8-bit sRGB, and a source tagged with another profile, or deeper
than 8 bits, decodes to half-float extended sRGB. Every Skia surface, wrapped
texture, readback, and image the renderer creates is tagged with the working
space; `Graphite.cpp` no longer passes a null color space.

Each frame records whether it draws a color beyond sRGB: a layer's style,
shadow, or backdrop tint, paint content (computed once when the command list
is built, gradient stops included), or a decoded image. `FrameRenderResult`
carries it as `needsExtendedRange`, the input to Phase 2.

The [graphics contract](nucleus-ui-graphics-contract.md) states the working
space, the blending rule, and the two linear intermediates; the SDK skill
teaches `Color(…, in:)` and `components(in:)`.

Evidence: a headless Graphite render of blend-mode, gradient, image, layer,
blur, and runtime-effect fixtures is byte-identical before and after on the
RTX 4070 Ti. CPU raster surfaces, which production uses only to rasterize
SVG, differ by at most one 8-bit step. A Display P3 color round-trips through
extended sRGB within one 16-bit step; a Display P3 PNG decodes to extended
sRGB within half-float precision, as do its downscaled decodes, and an
untagged PNG decodes as 8-bit sRGB. `NucleusTypesTests`,
`NucleusSkiaGraphiteTests`, `NucleusRendererTests`, `NucleusUITests`,
`NucleusRenderHostTests`, and `NucleusRenderModelTests` pass on Linux and
through the peer on macOS.

## Phase 2 — Content-driven backing stores on the hosts (complete)

Each host sizes a scene's backing store from Phase 1's content flag. A frame
is planned before its target is acquired; the plan's content range, extended
when the frame draws a color beyond sRGB, reaches the presenter through
`PresentationBackend.prepareTarget`, and the presenter reformats between
frames, never mid-frame. The renderer's per-output accumulator, paint and
shadow textures, and snapshots follow the same range.

- **macOS.** The `CAMetalLayer` is `bgra8Unorm` in sRGB for standard
  content, and `rgba16Float` in `extendedSRGB` with
  `wantsExtendedDynamicRangeContent` for extended content.
  `WindowScene.displayHeadroom` carries the screen's current and potential
  headroom from `NSScreen`, read each frame and on a screen change, with
  `onDisplayHeadroomChange`.
- **Linux window client.** The Vulkan swapchain prefers a half-float surface
  format for an extended scene where the driver's Wayland WSI offers one, and
  otherwise presents 8-bit sRGB, logging that extended content is clipped.
  NVIDIA's Wayland WSI offers no half-float format; Phase 3 replaces the
  swapchain with buffers the client allocates.
- **Android.** The swapchain keeps sRGB; Android's wide-color path waits for
  the Android render stack plan.

Gate evidence: on the RTX 4070 Ti, a frame plans standard for sRGB colors,
extended for a Display P3 red, and standard again, each rendered into a
target of its range (`ContentRangeTests` on `gpu-headless`); the Linux host
fixture app moves its window to extended range for the frames that draw P3
red and back, and its swapchain reports clipping on NVIDIA
(`NucleusLinuxHostIntegrationTests` on `gpu-drm`). On the Mac, the offscreen
Metal presenter keeps `bgra8Unorm` for sRGB, switches to `rgba16Float` for P3
red, which reads back as P3 red in extended sRGB (red above one, green and
blue below zero, each within 0.01), and returns to `bgra8Unorm`
(`NucleusRendererMetalTests` on `apple-gpu`); `DisplayHeadroomTests` cover
the headroom's range and its change callback. The `NucleusMacHost*`,
`NucleusUITests`, `NucleusRendererTests`, `NucleusRenderHostTests`, Linux
window client, and compositor renderer lanes pass.

## Phase 3 — Client-owned buffers on Linux (complete)

A Nucleus application on Wayland chooses every property of the buffer it
presents (format, modifier, size, and from Phase 6 its color description)
and commits it itself, with its synchronization and timing, in one surface
commit. Vulkan's Wayland WSI is gone from the window client: its Wayland
surface, the `waylandSwapchain` requirement set, and the swapchain's
extended surface-format selection, which Android, keeping sRGB, never used.
The rules live in the
[runtime architecture](nucleus-runtime-architecture.md#rendering-and-presentation).

Achieved state:

- `NucleusDrm` holds the DRM device, syncobj timelines, sync points, and
  sync_file transfers the compositor and the window client share.
- The renderer allocates `ExportedDmaBufImage`s: exportable images with an
  explicit modifier list and DMA-BUF planes, rendered to with an exportable
  SYNC_FD completion semaphore.
- `WaylandBufferPresenter` keeps each surface's pool of at most three
  buffers, from the surface's dmabuf feedback, created with
  `create_immed`, each on its own syncobj timeline. Frame callbacks pace the
  client, and the frame's target becomes a `wp_commit_timer_v1` timestamp;
  no FIFO barrier is used.
- The compositor logs a buffer committed while it still holds the buffer's
  last release point.
- Until Phase 6 tags them, an extended surface's buffers carry extended sRGB
  values a compositor without color management reads as sRGB, clipped.

Gate evidence, on the RTX 4070 Ti in `gpu-drm`:

- `gpuDRM_aWideGamutColorMovesTheWindowToExtendedRangeAndBack`: a P3 scene
  allocates half-float extended sRGB buffers and an sRGB one 8-bit buffers,
  switching between frames, although NVIDIA's WSI offers only 8-bit formats.
- `gpuDRM_anAnimatingWindowDrawsOnlyIntoReleasedBuffers`: 120 frames never
  commit a held buffer, keep at most three buffers of a size, and allocate
  only advertised format and modifier pairs. With the pool's release check
  removed, the compositor reports every reuse and the test fails.
- `gpuDRM_aScaleChangeReachesTheWindowWithoutAModeset`: reallocating from
  1.5x to 2x while the compositor shows the old buffers never reuses them.
- `ExportedDmaBufImageTests` and `DrmSyncobjTimelineTests`: exported images
  in both formats render and import elsewhere, and timelines cross
  processes.
- Every `NucleusWindowClient*`, `NucleusLinuxHostIntegrationTests`,
  compositor, renderer, and `gpu-headless` lane passes.

A fullscreen surface allocating from its scanout tranche needs display
planes the lanes' virtual outputs lack. The seat tier shows a fullscreen
kitty taking its scanout tranche and scanning out directly; a fullscreen
Nucleus application doing the same is open, and closes with a seat-tier
test once a Nucleus window can ask for fullscreen.

## Phase 4 — Output color state (complete)

Each output's `OutputState` carries its `OutputColorState`, the one value the
final pass and the color-management protocol read.

- `DrmConnectorDescription` parses the connector's EDID with
  `libdisplay-info` into `DisplayColorFacts`: the base block's primaries and
  gamma, CTA-861 BT.2020 colorimetry, HDR static metadata (PQ, HLG, and the
  desired luminances), and the connector's `max bpc` range, `Colorspace`
  values, and `HDR_OUTPUT_METADATA`. An EDID that fails to parse, wholly or in
  part, is named in the facts.
- `NucleusCompositorColorProfile` characterizes an ICC display profile through
  `lcms2`: native primaries recovered from the PCS colorants by undoing the
  profile's chromatic adaptation; sRGB, a power law, or inverted measured tone
  curves for a matrix profile; and a 33³ cube from sRGB to device values for a
  LUT profile.
- The configuration's `color_profile` names an absolute path per output, and
  an output entry names a display by make, model, and serial as well as by
  connector. `OutputTopology` resolves each output's state from its facts and
  profile, caches parsed profiles until the next reload, and logs a profile
  that fails as a configuration error while the output keeps its EDID state.
- The virtual backend takes display facts per output, so tests drive every
  characterization through the owner a session runs.
- `nucleus msg outputs` reports each output's color in one line, and a
  profile's failure beside it. wlr-output-management has no color fields;
  clients see output color through Phase 6's output image descriptions.

Gate evidence:

- `DrmConnectorDescriptionTests`: EDIDs built byte for byte for an sRGB, a
  Display P3, and an HDR10 monitor give their primaries, gamma, luminances,
  and depth; HDR10 needs the connector's metadata property and BT2020_RGB; a
  block that is no EDID and an extension with a bad checksum are named.
- `ColorProfileTests`: sRGB, Display P3 gamma 2.2, and measured-curve matrix
  profiles, and a LUT profile whose cube matches the panel's own conversion
  within 1% of white; a printer profile, bytes that are no profile, and a
  missing file are refused by name.
- `OutputTopologyTests`: an output's EDID state survives a mode change and a
  replug; a profile configured by the display's identity overrides it on any
  connector and a reload without it restores it; a missing profile leaves the
  EDID state and reports why.
- `OutputColorProfileTests`, `ControlProtocolTests`, and every compositor and
  session lane pass.

## Phase 5 — Composition in the working space and the final pass (complete)

Every output with a color pipeline composes into an `RGBA16F` accumulator in
extended sRGB, and one final pass per output writes the scanout buffer from
it. The CRTC's legacy color properties stay identity.

Achieved state:

- `FinalPassParameters` reduces an output's `OutputColorState`, night light,
  gamma ramp, and target depth to one SkSL shader's inputs: decode sRGB, one
  3×3 matrix (sRGB to XYZ, the night-light shift, Bradford adaptation to the
  display's white, XYZ to the display, normalized so white peaks at one),
  clip negatives to zero and divide a color above one by its largest
  component, encode (sRGB, a power law, PQ, HLG, measured tone curves, or a
  33³ cube sampled tetrahedrally), the 1024-entry `wlr-gamma-control` ramp,
  and a 64×64 void-and-cluster blue-noise dither to the target's depth. The
  CPU evaluation is the shader's reference. An output whose parameters are
  the identity on 8-bit sRGB skips the conversion and keeps direct scanout.
- Night light is the `night_light` configuration section (`enabled`,
  `temperature` from 1000 K to 6500 K, a `schedule` of `from` and `to`), with
  a thirty-minute fade in mireds stepped every ten seconds; the compositor
  re-evaluates it on that cadence and on reload.
- The scanout format follows the link: `ABGR2101010` first when the link
  carries ten bits or more, `XRGB8888` otherwise. A connector with `max bpc`
  has it set to its top, and that is the link's depth. A connector without
  it leaves the depth to its driver, which reduces a deeper buffer with its
  own dithering, so ten bits are scanned out. The attach log names the link
  depth and whether the output preserves sRGB.
- Direct scanout is blocked as `color conversion` on an output whose final
  pass converts, and the scanout tranche is offered only on outputs that
  preserve sRGB. Variable refresh follows a client's window filling the
  output, so a converted fullscreen client still sets the display's cadence.
- Screen capture reads the composition, before the final pass; a writeback
  capture reads what the display is sent. `docs/drm-color-debugging.md`
  describes both.
- The shell's wallpaper takes its image's own pixel size; a fixed 16:9 source
  size had cropped and scaled every other aspect ratio.
- The frame clock's lead is capped at a refresh less the commit margin, so a
  frame that once cost more than the cap misses one vblank instead of aiming
  every later frame two vblanks out.

Gate evidence:

- `FinalPassTests` on `gpu-headless`: an sRGB display is the identity within
  one 8-bit step; the shader agrees with the CPU reference within 1.1 steps
  (mean below 0.45) across a sweep of colors on a Display P3 display, where
  sRGB red lands at (0.9175, 0.2003, 0.1386) in the panel's encoding; a
  shallow gradient dithers to its value; a gamma ramp is the last stage; and
  an unchanged frame through the final pass draws nothing new.
- `ColorTests` in `session-kms`: night light at 3000 K leaves the composited
  capture white while the vkms writeback of the same frame is red 250 or
  above, green 160–200, and blue 85–130.
- `DrmFormatsTests` and `DrmColorCursorTests`: a ten-bit link selects
  `ABGR2101010` and an eight-bit one `XRGB8888`; legacy color properties are
  identity with `max bpc` at the connector's top. `NightLightTests` and
  `NightLightConfigTests` cover the schedule and its validation.
- In `session-seat` on the RTX 4070 Ti and its Dell, whose EDID makes the
  final pass convert: kitty tiles present at every 120 Hz refresh, plain and
  blurred, through the final pass; fullscreen kitty is composed with
  `color conversion` named as the block, and a fullscreen client drawing
  below the display's rate is shown at its own cadence under variable
  refresh. The connector has no `max bpc`, so the driver chooses the link,
  and the attach line reads `scanout=AB30 link_bpc=10`.
- Every Linux lane, and `apple-gpu` and `NucleusRendererTests` on the Mac.

The wide-gamut client buffer this phase's gate also named moves to Phase 6,
which tags client buffers.

## Phase 6 — Wayland color management (complete but for the KWin comparison)

Clients describe their buffers with `wp_color_manager_v1` and
`wp_color_representation_v1`, and the renderer reads each buffer in the space
its surface declares. The gate's comparison of a Nucleus application under
KWin's color management runs where a KWin session does; it has not run yet.

Achieved state:

- `wp_color_manager_v1` version 3 advertises the perceptual and relative
  intents, which convert identically (relative to white, clipping out-of-gamut
  colors keeping their hue); ICC, parametric, `set_primaries`,
  `set_tf_power`, `set_luminances`, mastering primaries, extended target
  volume, Windows scRGB, and, from version 3, Windows BT.2100; every named
  primary set but CIE 1931 XYZ, whose blue has no luminance; and every named
  transfer function but the two logarithmic ones, with `srgb` and `ext_srgb`
  only to version 1 and `compound_power_2_4` from version 2.
- A parametric description becomes a `SurfaceColorSpace`: its primaries and
  its transfer function scaled so its reference white decodes to one, the
  working space's SDR white. PQ and HLG take their reference white, and HLG
  the BT.2100 system gamma for its peak. Minimum luminances are not applied.
  An ICC description is read by skcms, the parser that renders it: a version
  2 or 4 RGB display or color-space profile that skcms turns into a color
  space is accepted, anything else fails as `unsupported`. Output profiles
  stay with lcms2, which characterizes the display for the final pass.
- A surface's description is pending state latched by `wl_surface.commit`
  with its buffer. The renderer reinterprets the buffer's image in that space,
  and a frame that samples a non-sRGB buffer composes in extended range.
  Direct scanout requires the surface's space to equal what the output scans
  out, and the scanout tranche is offered wherever the output scans out a
  known space.
- An output describes what it shows: its ICC profile when one characterizes
  it, else parametrically, an SDR output's maximum being its reference white.
  A change sends `image_description_changed` before `wl_output.done`.
  Description identities are never reused; an output's stay stable while its
  color state does.
- Surface feedback prefers the description of the output the surface is on
  with the largest scale, and announces a new one when that output changes or
  its color does.
- `wp_color_representation_v1` advertises premultiplied electrical alpha and
  identity coefficients at full range, which every RGB buffer already is, and
  refuses a chroma location on an RGB buffer at commit. The other alpha
  modes and the YCbCr coefficients, ranges, and chroma locations join with
  the [GPU driver plan's Phase 5](gpu-driver-capability-adoption-plan.md)
  planar import.
- Nucleus's window client declares sRGB on every surface, and follows the
  compositor's preferred description when it is an SDR space the final pass
  encodes: it renders through its own final pass into 8-bit buffers in that
  space and declares the preferred description on the frames it renders so.
  Under a compositor without the protocol it presents sRGB, undeclared.

Gate evidence:

- `ColorManagementTests` in `NucleusCompositorWaylandRuntimeTests`: the
  advertisement per version; a description latching with its commit and
  unsetting; every creator and surface error the protocols name, including a
  failed description and an unadvertised intent; ICC files that are valid,
  offset, an input profile, not a profile, empty, or past their file; a
  description destroyed while in use; an output's description and
  information, and its change announced before `done`; surface feedback
  following its output; and every color representation error, with identity
  at full range accepted on an RGB buffer.
- `gpuDRM_aWindowOnAWideGamutOutputRendersToItsSpace` in `gpu-drm`: a window
  on a Display P3 output renders to the output's space and declares it, and
  the composition shows the sRGB color it draws, (24, 51, 77) for
  (0.1, 0.2, 0.3); with the declaration removed it shows (36, 54, 76), the P3
  values read as sRGB.
- `aWideGamutBufferReachesTheDisplayConverted` in `session-kms`: the vkms
  output, characterized by a Display P3 profile, shows the shell's sRGB red
  wallpaper, rendered and declared in P3, as red in the composited capture and
  as the P3 values of that red in the writeback.

## Phase 7 — HDR output (complete)

An output whose display and connector support HDR10 runs in it when its
configuration says `hdr`, and shows SDR content at the configured SDR white.

Achieved state:

- `outputs[].hdr` runs an output in HDR10 and `outputs[].sdr_white` sets SDR
  white in cd/m², 203 by default after ITU-R BT.2408, between 80 and 1000. SDR
  white is the HDR output's brightness: SDR content dims or brightens with it
  while HDR highlights keep their headroom, as display brightness does on
  macOS. A brightness control, when Nucleus has one, sets it.
- An HDR10 output's state is BT.2020 primaries and PQ, reference white at SDR
  white, and its display's EDID peak, or 1000 cd/m² when the EDID has none;
  its `HDRSignal` carries the display's own primaries and luminance range.
  The ICC profile characterizes SDR mode only. Turning HDR10 on or off is a
  modeset; changing SDR white is not.
- The connector signals `Colorspace` `BT2020_RGB` and an
  `HDR_OUTPUT_METADATA` infoframe (ST 2084, the display's primaries, peak,
  frame-average, and minimum luminance) in HDR10, and `Default` without
  metadata in SDR, which also clears what another compositor left. HDR10
  scans out `ABGR2101010` only.
- An output that cannot run HDR10 runs in SDR and names why in
  `nucleus msg outputs` as `HDR error`: a display or connector without HDR10
  support, a connector without the properties, a kernel that refuses the
  metadata, or no ten-bit layout shared by plane and renderer.
- The final pass's third step fits the display's headroom, its peak over
  reference white: a color's largest component rolls off exponentially from
  three quarters of the headroom toward it, keeping hue. In SDR the headroom
  is one and the step is the clip it was.
- An HDR10 output's Wayland description is BT.2020 and PQ at its SDR white,
  with the display's own primaries and luminance as its target and its peak
  and frame average as maxCLL and maxFALL. Nucleus's window client reads the
  headroom of the display the compositor prefers a surface for into
  `WindowScene.displayHeadroom`, as macOS reads `NSScreen`'s.

- A JPEG carrying a gain map (Ultra HDR, ISO 21496-1, or Apple's) decodes
  its gain map beside its base image through Skia's gain-map decoder, which
  Collider's Skia build enables. Drawing it applies the gain map at its
  canvas's headroom through Skia's gain-map shader: an output's own headroom
  in the compositor, and in an application the display headroom its host
  reports, the same value as `WindowScene.displayHeadroom`. Paint that shows
  such an image draws in the extended range and keys its cached texture on
  that headroom, so it redraws when the headroom changes and only then.

Gate evidence:

- `FinalPassTests`: on a 600 cd/m² HDR10 display with SDR white at 203,
  white lands on PQ's code for 203 cd/m², an SDR gray on its share of it, a
  highlight below the knee on its own luminance's code, and a highlight far
  beyond on the peak's; the shader agrees with the reference through
  highlights past the peak on the GPU.
- `DrmColorCursorTests`: SDR and HDR10 connector signaling, and the
  infoframe's layout. `OutputTopologyTests`: HDR10 on and off by modeset, SDR
  white without one, and the SDR fallback with its reason.
- `GainmapImageTests`: an Ultra HDR image the test builds (test support's
  `TestUltraHDR`) decodes with its gain map, also downscaled; on the GPU its
  boosted half reads its base at headroom 1, twice its light at 2, and four
  times at 4 and 8, its gain map's capacity; paint showing it redraws when
  its output's headroom goes from 1 to 4, which fails with the headroom out
  of the paint cache's key.
- `gpuDRM_aWindowOnAnHDR10OutputLearnsItsHeadroom`: an application on a
  1000 cd/m² HDR10 output reads a headroom of 1000/203.
- `anHDR10DisplaySignalsHDR10` in `session-seat`, on the RTX 4070 Ti and its
  Dell over HDMI: the kernel's connector state, read back without DRM master,
  is `BT2020_RGB` with an ST 2084 infoframe carrying the panel's peak, on
  `AB30` scanout.

## Phase 8 — Per-plane KMS color pipeline (complete)

Complete. Where the kernel's per-plane color pipeline (kernel 6.19 and later, with a
driver that implements it) can express a conversion, program it instead of
composing:

- Direct scanout of a client buffer whose color differs from the output's:
  the plane's pipeline performs the buffer-to-output conversion, and
  eligibility requires a pipeline that can.
- The final pass offloads to the primary plane's pipeline when it can express
  every stage in use, dither excepted only at ten bits or more.

Target the upstream interface only, never a vendor control. A pipeline
missing a needed stage leaves the conversion in the shader.

### What the pipelines offer

The compositor sets `DRM_CLIENT_CAP_PLANE_COLOR_PIPELINE` and reads each
plane's `COLOR_PIPELINE` choices and their chains of colorops:

- **NVIDIA 620 (RTX 4070 Ti).** Each primary plane offers "NVIDIA Full": a
  3×4 matrix, a PQ EOTF curve, a 1024-entry 1D LUT, a multiplier, a 3×4
  matrix, then a fixed inverse PQ EOTF, a matrix, a 1024-entry 1D LUT, a
  matrix, a fixed PQ EOTF, and a matrix. Every stage but the two fixed
  curves can be bypassed. The fixed pair brackets the second LUT, so that
  LUT, programmed as the fixed curves' inverses around a target function,
  gives any per-channel function of the linear values the first matrix
  writes. The blending space downstream sees the values the chain ends
  with. The CRTC's own regamma is a vendor property and stays unused.
- **vkms.** Only the module's default device carries pipelines; devices made
  through configfs refuse the client cap. Each plane offers an sRGB EOTF
  curve, two 3×4 matrices, and an inverse sRGB EOTF curve, and the device
  has a writeback connector, which shows the values a pipeline produced.
  The test seat loads the module with its default device. vkms renders
  through another device's GPU and copies into its 8-bit linear buffers, so
  it never scans a client buffer out and never offloads the final pass; its
  pipeline is checked by committing a solved conversion over a known frame.

### The conversion a plane takes

A client buffer's conversion to an output is the final pass's steps for that
buffer's space: decode its transfer function, one matrix from its primaries
to the display's with Bradford adaptation, night light's gains, and the
brightest-white scale, and encode with the display's transfer function or
tone curves, the gamma ramp folded in. A plane takes it only when the
shader's remaining steps have nothing to do:

- every buffer color comes out of the matrix inside the unit cube: no entry
  is negative, which the shader clips and a plane need not, and no row sums
  past one, so no color needs the headroom fit, which scales a color by its
  largest component. That holds for a buffer whose gamut lies inside the
  display's, under night light or none. Night light balances white as a
  display does, scaling each of the display's linear channels to the black
  body's white, so it adds no negative entry;
- the buffer is parametric, not an ICC profile, and the output has no LUT
  profile.

The plane does not dither, where the final pass dithers to the target's
depth; the buffer's own depth already bounds the steps a converted gradient
can show, so the difference stays within one code.

A solver maps the three stages onto a pipeline in order: the decode onto the
per-channel colorops before a matrix colorop, the matrix onto that colorop,
and the encode onto the per-channel colorops after it. A per-channel segment
expresses its function through a curve colorop whose type is that function,
with every other colorop in the segment bypassed, or through its one 1D LUT,
computed as the inverse of the fixed colorops after it, the function, and
the inverse of the fixed colorops before it. A pipeline the solver cannot
fill leaves the buffer composed.

### Integration

- **Discovery.** Each output's primary plane records its pipelines and
  colorops, with their property and enum ids, at bring-up.
- **Eligibility.** Direct scanout of a buffer in the output's scanout space
  stays as it is; a buffer in another space is eligible when its conversion
  qualifies and the solver fills a pipeline. The output offers its plane's
  formats in dmabuf feedback when it can show some space directly or its
  primary plane has a pipeline.
- **Commit.** A scanout commit sets the plane's `COLOR_PIPELINE` and its
  colorops' bypass, curve, matrix, and LUT values, the blobs made once per
  conversion and kept while it holds. Every other commit sets
  `COLOR_PIPELINE` to bypass.
- **Final-pass offload** follows direct scanout: the composition then writes
  sRGB-encoded values at ten bits or more straight into the scanout buffer,
  allowed while every surface on the output is in sRGB, so its values stay
  in the unit cube, and the primary plane's pipeline converts them.

Gate, met: a reference evaluation of each solved pipeline, with its LUTs'
interpolation and its matrices' fixed point, agrees with the final pass's
reference within half a ten-bit code over an 18³ grid, for the NVIDIA and
vkms chains, and fails with errors near 124 codes when the solver's LUT
skips the fixed curves' inverses. On the GPU lane, vkms's default device,
committed with the solved night-light conversion over a frame of known
colors, writes back the final pass's values within one code. On the seat
tier, with each display characterized by an sRGB, gamma 2.2 profile so the
encoding needs a LUT, the RTX 4070 Ti, which has no writeback, takes the
solved "NVIDIA Full" pipeline: a fullscreen kitty under night light scans
out directly, and its primary plane converts the composition of the
10-bit AB30 scanout. The NVIDIA driver offers no 16-bit unsigned render
target, so an 8-bit-only display device keeps the conversion in the shader.

## Phase 9 — Durable documentation (complete)

The output color state, the final pass, scanout depth, the direct-scanout
color rule with the plane pipeline, client descriptions, and capture live in
the runtime architecture's output color section; the working space stays in
the graphics contract.

## Relationship to other plans

- This plan supersedes Phase 6 of the
  [GPU driver capability adoption plan](gpu-driver-capability-adoption-plan.md).
  Its entry condition, a product client that declares color metadata, no
  longer gates the work: correct color on wide-gamut monitors needs no client
  cooperation.
- Phase 4 builds on the output owner, `OutputState`, and the virtual
  backend, as the [shell-agnostic compositor boundary](shell-agnostic-compositor-architecture.md#outputs) describes them.
- Phase 5's final pass runs at the end of each output's composition, which
  each output's clock schedules against its repaint deadline, as the
  [runtime architecture](nucleus-runtime-architecture.md#presentation-clocks) describes; its cost is part of
  the measured composition cost.
- The [render concurrency plan](render-concurrency-and-presentation-pipeline-plan.md)
  moves composition off the main thread; the final pass moves with it.
- [Glyph dilation](text-glyph-dilation-plan.md) validates against the
  color-managed outputs this plan produces.
