# Debugging output color

Each output has one [color contract](../../architecture/bitmeadow-runtime-architecture.md#output-color).
Identify the source, working-space composition and conversion applied by
the shader or primary plane before changing any stage.

## Where colors change

1. **Composition.** Each output composes into its accumulator, an `RGBA16F`
   image in extended sRGB: sRGB primaries and transfer, extended beyond
   `0...1` for colors outside sRGB. Tagged client buffers convert from
   their declared space. Untagged buffers enter as sRGB.
2. **The final pass** normally converts the accumulator into the scanout
   buffer. When the primary plane converts an sRGB composition the
   shader leaves that conversion to the plane. For shader conversion,
   check the stages in order.
   1. Decode sRGB to linear light, preserving sign.
   2. Apply the matrix for display primaries, Bradford white adaptation
      and night light.
   3. Clip negative components and fit the output's headroom while
      preserving hue, using the HDR roll-off above the knee.
   4. Encode with the display transfer function, ICC tone curves or a
      LUT profile's 33³ cube with tetrahedral interpolation.
   5. Apply the `wlr-gamma-control` ramp.
   6. Dither with blue noise to the scanout depth.
3. **KMS.** The CRTC's `DEGAMMA_LUT`, `CTM`, and `GAMMA_LUT` are held at
   identity on every commit, `Broadcast RGB` at full, and `max bpc` at the
   connector's maximum. A ramp another compositor or a tool such as
   `wlsunset` left on the CRTC is cleared by the first commit.

`FinalPassParameters.evaluate` in
`frameworks/rendering/Sources/FrameExecution/OutputColorPipeline.swift` is
the same steps on the CPU, without the dither. `FinalPassTests` holds the
shader to it on the GPU.

## Finding the wrong side

- **Compare the two captures.** `nucomp msg capture <output> <file>
  --source composited` copies the composed image or directly displayed
  client content before display conversion. `--source writeback`, on a connector with
  writeback, reads what the display controller sent. Screenshots and screen sharing read
  the composited side, so they look the same on any machine.
- **Composited is wrong:** the problem is in a client's buffer or in
  composition. The display's characterization is irrelevant.
- **Composited is right and the display is wrong:** check what the output's
  final pass converts with. `nucomp msg outputs` reports each output's color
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
- **Night light and gamma tools.** Repeat with night light off and
  without a `wlr-gamma-control` client. Check whether the conversion
  moved between the shader and the plane.

## Direct scanout

For [direct scanout](direct-scanout.md), compare the client description
with the output encoding. A match can pass through. Otherwise check the
primary plane's conversion solution, including night light and gamma.
An advertised layout alone cannot prove that this buffer's conversion
fits. When the conversion needs the shader the client composites. Direct
scanout bypasses shader dithering. Check the actual plane state alongside
writeback when comparing the two paths.

On NVIDIA, the attach log's `output_curve` says whether the CRTC encodes.
Where it does, `NV_CRTC_REGAMMA_TF` is PQ exactly while the primary plane's
`COLOR_PIPELINE` is NVIDIA Lite. Either without the other shows wrong
colors. Both are neutral on an HDR output, after Ctrl+Alt+F-keys and after
the session. When another desktop looks wrong afterwards, read the
`NV_PLANE_*` properties too. They show what the driver kept, and read as
neutral while a pipeline is set. The driver's link checksum compares what reaches the monitor
with a picture sent unconverted, as the
[qualification](compositor-hardware-qualification.md#logarithmic-output-table)
did. Acceptance of a LUT or matrix only establishes that the driver took
the program.

## Physical color chart

Compare the same neutral ramp and six patches on virtual writeback
and the physical display. Coordinate the physical run with an observer.

```sh
collider test session-kms.linux-x86_64 --filter theNeutralRampAndPrimariesReachWriteback
collider test session-seat.linux-x86_64 --filter neutralRampAndPrimariesOnThePhysicalOutput
```

The fixture shell leaves the untagged chart alone on the output.
Check the reported ICC profile, displayed plane conversion and direct
scanout state after settling. A startup log can describe an earlier
frame. The physical test holds the chart for seven seconds. Record
neutrality, patch order and the previous desktop's color on return.
Virtual writeback checks the profile against an independent gamma
calculation. It cannot qualify the physical display engine. Follow
the [NVIDIA restrictions](compositor-hardware-qualification.md#nvidia-plane-color-qualification).
