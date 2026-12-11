# Debugging output color

Every color the compositor shows goes through one place: each output's final
pass. When an output's colors look wrong, find out which side of the final
pass is wrong, the composition or the conversion, before changing either.

## Where colors change

1. **Composition.** Each output composes into its accumulator, an `RGBA16F`
   image in extended sRGB: sRGB primaries and transfer, extended beyond
   `0...1` for colors outside sRGB. Client buffers enter as sRGB. Nothing on
   this side knows the display.
2. **The final pass** (`core/swift/Sources/NucleusRenderer/render/FinalPass.swift`)
   converts the accumulator into the scanout buffer, in this order:
   1. decode sRGB to linear, sign-preserving;
   2. one 3×3 matrix: sRGB to the display's primaries, Bradford adaptation to
      the display's white, and night light's shift from 6500 K to its
      temperature, normalized so white's brightest channel is one;
   3. clip: negatives to zero, and a color above one divided by its largest
      component, which keeps its hue;
   4. encode with the display's transfer function: sRGB, a gamma, PQ, HLG,
      an ICC profile's tone curves, or a LUT profile's 33³ cube, sampled
      tetrahedrally;
   5. a `wlr-gamma-control` ramp, the last color stage, as the protocol
      requires;
   6. blue-noise dither to the scanout depth.
3. **KMS.** The CRTC's `DEGAMMA_LUT`, `CTM`, and `GAMMA_LUT` are held at
   identity on every commit, `Broadcast RGB` at full, and `max bpc` at the
   connector's maximum. A ramp another compositor or a tool such as
   `wlsunset` left on the CRTC is cleared by the first commit.

`FinalPassParameters.evaluate` in
`core/swift/Sources/NucleusRenderer/presentation/OutputColorPipeline.swift` is
the same steps on the CPU, without the dither. `FinalPassTests` holds the
shader to it on the GPU.

## Finding the wrong side

- **Compare the two captures.** `nucleus msg capture <output> <file>
  --source composited` reads the accumulator: what was composed, in sRGB,
  before any display conversion. `--source writeback`, on a connector with
  writeback, reads what the display controller sent. Screenshots and screen sharing read
  the composited side, so they look the same on any machine.
- **Composited is wrong:** the problem is in a client's buffer or in
  composition. The display's characterization is irrelevant.
- **Composited is right and the display is wrong:** check what the output's
  final pass converts with. `nucleus msg outputs` reports each output's color
  source (EDID, an ICC profile, or the sRGB default), its primaries and
  transfer, and a configured profile that failed to load. An EDID that
  misstates the panel is common; a calibrated ICC profile set as the output's
  `color_profile` overrides it.
- **HDR10** shows as `in HDR10` in the output's color line, and an `HDR
  error` line says why an output the configuration runs in HDR10 is in SDR.
  The attach line in the compositor's log names `hdr10` and the SDR white.
  The connector's `Colorspace` and `HDR_OUTPUT_METADATA` can be read without
  DRM master (`drm_info`, or `modetest -c`): `BT2020_RGB` and a blob in
  HDR10, `Default` and 0 in SDR. SDR content too dim or too bright in HDR10
  is `sdr_white`; highlights clipped flat at the display's peak are its EDID
  peak luminance, which the roll-off fits.
- **Night light and gamma tools** both act in the final pass: turn night
  light off in the configuration and stop any `wlr-gamma-control` client
  before suspecting the conversion. Night light is applied after the
  display's conversion and a gamma ramp after night light, so a gamma tool
  sees its own ramp applied last.

## Direct scanout

A fullscreen client buffer scans out without composition only while the
output's final pass leaves sRGB as it is: an sRGB display, no night light, no
gamma ramp. Otherwise the scanout decision names `color conversion`, and the
surface's dmabuf feedback stops offering the planes' layouts. A client buffer
that scans out directly is not dithered.
