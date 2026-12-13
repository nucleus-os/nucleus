# Shell capture tools plan

Status: active. Phase 1 follows Phase 6 of
[screen capture](../screen-recording-plan.md). Phase 2 follows the
[NitroUI decision](nitroui-shell-plan.md).

## Invariant

The compositor's capture engine produces every pixel, and
[screen capture](../screen-recording-plan.md) owns the screenshot tools,
the portal and recording. This plan adds what a person does with a capture
afterward. No tool reads pixels by another path, and none shows an excluded
window.

## Phase 1 — Color picker and capture destinations

- **Color picker.** A `pick-color` command freezes the output, shows a
  magnified loupe under the pointer, moves by pointer and arrow keys, and
  copies the color in the configured notation. It samples through the same
  capture as the portal's `PickColor` and reports the output's color space.
- **Destinations.** A screenshot goes to a file, the clipboard, or a
  configured command that receives the file. Offer JPEG and WebP beside the
  default PNG, a file name pattern, and the last region as a starting
  selection.
- **Commands.** `screenshot` shell commands for a region, a window and an
  output, usable from binds, the bar and the launcher.

Gate: the picked color matches the displayed pixel within a code on a
standard and a wide-gamut output; each destination receives the capture
once; a failing command reports its error and keeps the file.

## Phase 2 — Annotation editor

After the NitroUI decision, in the authoring model it selects: an editor
that opens a new capture or an existing image. Tools: brush, highlighter,
line, arrow, rectangle, ellipse, text, numbered markers, blur, eraser and
crop, with undo. Optionally frame the result with padding, a gradient,
rounded corners and a shadow. Save, copy, or capture again.

Gate: every tool's result is identical in the saved file and on screen at
fractional scale; blur removes the underlying pixels from the saved file;
undo returns to each prior state exactly.
