# Screen capture and recording plan

Status: active. Phases 1 through 3 are complete. Phase 4 follows native
shell completion Phase 1, system services Phase 1 and configuration and
control Phase 2. Before Phase 5, finish surface hosting Phase 3 and then
configuration and control Phase 3 in the [shell order](../README.md#desktop-shell-parity).

## Invariant

One compositor-owned capture engine produces output and toplevel frames
from the authorized scene, including content displayed on hardware planes.
Wayland capture protocols, portals, PipeWire, screenshots and recording
are adapters over that engine.

## Current disposition

Compositor-owned capture scheduling, damage tracking, GPU-backed frame
production, and the `wlr-screencopy` adapter are implemented with focused
tests. A new composition records its copies in the frame's submission.
Direct and unchanged frames use a separate submission. Both
`wlr-screencopy` and `ext-image-copy-capture-v1` share this path.
Pairing delivery with presentation establishes which frame was copied.
The [concurrent reader case](compositor/compositor-hardware-qualification.md#presentation-failure-cases)
separately checks source reuse when the display retires first.
Recordings take every frame an output shows. The plan
resumes with external publication. Do not create another capture owner or
renderer readback pipeline.

## Phase 1 — Frame copies that cost the compositor no main-thread work

Complete. A capture is part of a frame. The renderer keeps the copies asked of
each output and hands them to the output's next frame; an output with copies
waiting renders even when nothing changed. Each copy names a destination, a
source region in output pixels, the size the GPU scales to, and the cursor to
draw:

- A composited frame draws its copies in its own recording, after presenting,
  from the composed image.
- A frame that scans a client buffer out directly copies that buffer in a
  submission of its own, consuming the acquire the frame would have dropped.
  An active capture no longer blocks direct scanout.
- A pass that draws nothing new copies what the output shows: its composed
  image or the client buffer it still scans out.

A client DMA-BUF is drawn into directly, complete at the submission's serial.
Workers write GPU readback rows into the control socket's memfd or the
client's `wl_shm` buffer. A capture retains the destination and the readback
through the final write. The
Wayland runtime's `FrameCopyScheduler` pairs each copy with the submission of
the frame that took it, at the end of the render pass, and delivers it with
that submission's presentation: `wlr-screencopy`'s `ready` carries the
presentation time, and the control socket's `capture` carries the
presentation's sequence and time. The Skia readback of the last composed
image, the screencopy wait for a later submission, and the main-thread memfd
copy are deleted.

Gate evidence: `gpuDRM_frameCopiesMatchPresentedPixelsAt4K` on the RTX 4070 Ti
rendered 3840×2160 frames with and without a shared-memory copy. Each copy
held the frame's pixels and added less than one 120 Hz refresh of main-thread
time in that [measurement](../graphics/render-benchmarking.md#frame-copies-and-live-scheduling). The same test copies a directly scanned-out client buffer and
matches its color, and copies an unchanged frame without presenting one.
`FrameCopySchedulerTests` covers the pairing in both report orders, a late
submission report, unchanged and discarded frames, cancellation, and output
removal.

## Phase 2 — Complete modern Wayland capture adapters

Complete. Every capture protocol is an adapter over the frame copies:

- `ext-foreign-toplevel-list-v1` lists the desktop's application windows under
  identifiers every client shares for a window's lifetime, follows their
  titles and app ids, and reports their closing.
- `ext-image-copy-capture-v1` captures outputs and listed windows. A session
  states its buffer size, the `wl_shm` formats, and the DMA-BUF device and
  modifiers the renderer imports; it resends them when the source changes
  size and fails a frame whose buffer no longer fits. A session on an output
  that is removed or a window that closes stops.
- An output frame after the first waits for a change and does not force a
  frame of its own; a cursor move releases it when cursors are painted. The
  renderer numbers each output's shown frames and reports each frame's damage
  in output pixels, so a frame reports exactly what changed since the
  client's previous frame, its cursor's old and new rectangles included, or
  the whole buffer when frames were skipped. `wlr-screencopy`'s
  `copy_with_damage` takes the same path, per manager binding.
- A window frame is a layer copy: the renderer draws the window's layer
  subtree as it is now, at its output's scale, offscreen over transparency,
  and copies it in a submission of its own. A frame after the first waits
  until the window's client commits or its layout changes.
- Cursor sessions are accepted and report no cursor image: cursors are drawn
  into frames when a session asks for them.

Gate evidence: `ExtImageCopyCaptureTests` covers buffer constraints, a first
frame and a waiting second frame with its exact damage, skipped frames, output
removal, duplicate frames, window sessions that copy their layers and wait
for their own window, and a closing window. `ExtForeignToplevelListTests`
covers shared identifiers, titles, closing, and stopping.
`FrameCopySchedulerTests` covers waiting copies and damage across frames. On
the RTX 4070 Ti, `gpuDRM_frameCopiesMatchPresentedPixelsAt4K` shows a waiting
copy draws no frame of its own, takes the next changed frame with that frame's
damage, and that a layer copy holds its subtree over transparency.

## Phase 3 — Recordings of every presented frame

Complete. The control socket's `record` copies every frame an output shows,
scaled on the GPU (960 pixels wide by default, even dimensions at the output's
aspect), into a ring of shared-memory slots: one memfd the response carries,
a header page of one state word per slot, then the slots. Validate the
format, stride and complete page-rounded extent before mapping. Seal the
size before sharing and verify those seals before checking the length.
Each peer uses release and acquire ordering to hand off a slot. The
compositor also excludes outstanding writers from its own records.
A reader changing a shared word cannot authorize a second writer.

A recording keeps one frame copy waiting for the output's next changed frame;
the render pass whose frame takes it queues the next, so every frame the
output shows takes a copy, composited or scanned out directly, and an idle
output records nothing and draws nothing extra. Each frame arrives on the
connection as `recorded-frame` with its slot, the output's frame number, and
its presentation. A frame that finds every slot held is not copied: the next
frame's number shows the gap, and the compositor never waits for the reader.
The session forwards frames to the client and stops the recording when the
client closes its connection; a client whose socket fills is ended with
`watchOverflow`.

`nucleus msg record <output> <directory>` writes `frames.bgra`, the frames
back to back in a layout `ffmpeg -f rawvideo -pixel_format bgra` reads, and
`timeline.json`: each frame's position, number, and presentation, the frames
lost, and the session's events while it recorded. The session tests'
`TestRecorder` holds a recording's frames as captures.

Gate evidence: `aRecordingHoldsEveryFrameKittyTilesThrough` records kitty
through six tiles on the KMS tier and on the seat tier at 3840×2160 and
120 Hz: no frame is lost, every frame carries its presentation, the output
presents at every refresh with at most one missed deadline, and the last
frame shows kitty where its window rests. `ControlProtocolTests` hands a ring
slot between the two sides. `LinuxSessionTests` runs `nucleus msg
record` through the real supervisor and writes the frames and a timeline that
counts the lost frame.

## Phase 4 — Publish screen and window streams through the portal

Applications never speak the capture protocols: browsers, Electron
applications such as Discord, Zoom, OBS, and every Flatpak ask
xdg-desktop-portal's ScreenCast interface and receive frames over PipeWire.
The ownership follows GNOME's and KDE's: the compositor produces the
PipeWire streams, because the frames are its own; the shell is the portal
backend, because choosing a source is user interface; xdg-desktop-portal
mediates applications and grants each one only the node it was given.

- **Backend registration.** The shell implements
  `org.freedesktop.impl.portal.ScreenCast` and `Request`/`Session` on the
  session bus and installs `nucleus.portal` and `nucleus-portals.conf`, which
  xdg-desktop-portal selects for `XDG_CURRENT_DESKTOP=Nucleus`. Interfaces the
  shell does not implement fall to the GTK backend.
- **Ownership.** Keep portal authorization on its policy owner and stream
  callbacks on one PipeWire owner. Apply the
  [desktop channel limits](desktop-concurrency-plan.md#phase-2--establish-bounded-handoffs-and-executor-rules)
  to outstanding copies, bytes, rights and retained results. The GPU owner
  reports copy completion and the display owner reports presentation.
  Correlate by output generation and submission. Preserve the distinct
  release points for a consumer, the GPU and the plane. A blocked consumer
  can exhaust only its admitted slots. Record dropped frames and carry
  damage forward. Recheck capture authority before delivery and discard
  stale results on lock, revocation, renderer loss or output replacement.
  An output copy uses the confirmed assignment's sources in scene order,
  including unchanged planes and any composed group. Preserve the same
  commit identities through copy and flip in either completion order.
  Reject results from a failed assignment. Track plane movement, removal
  and content changes in stream damage even when no GPU draw occurred.
  A window copy stays scoped to its authorized surface tree.
- **Hidden windows.** Exercise a callback-paced client on another
  workspace. A permitted live window stream with consumer credit can
  request progress on its own clock, capped at the negotiated rate.
  Use the [callback pacing rules](../architecture/nucleus-runtime-architecture.md#presentation-clocks)
  and coalesce multiple streams with visible demand. Keep display
  membership, focus and input unchanged. A stalled reader, picker
  thumbnail or remembered grant alone cannot sustain redraws. Stop on
  lock, exclusion, revocation or loss of the last live stream.
- **Streams.** The compositor's PipeWire owner services its loop and creates
  one video source node per capture session, on a typed control request only
  the current shell generation's private connection may make; the reply is the
  node id the portal hands to xdg-desktop-portal. Sources are an output, a
  window (from the window capture of Phase 2), and a virtual output, a
  headless output added to the layout for the session's lifetime, for
  streaming a second screen.
- **Buffers.** Streams offer DMA-BUF first, with the formats and modifiers
  the renderer exports, and negotiate a modifier with the consumer through
  PipeWire's two-step fixation; consumers without DMA-BUF get `MemFd`
  buffers. The compositor allocates every buffer and each frame copy writes
  one directly, as recordings' copies do, scaled on the GPU when the consumer
  asks a smaller size. With a consumer that accepts `SPA_META_SyncTimeline`,
  the buffer is queued with the copy's DRM syncobj point; otherwise it is
  queued once the copy completes, observed off the main actor, because
  NVIDIA's driver gives DMA-BUFs no implicit synchronization.
- **Frames.** Produce frames only for source changes, capped at the
  negotiated rate. Use confirmed presentation time for an output and
  capture time for an independent window sample. A hidden sample
  supplies no display feedback. Derive `SPA_META_VideoDamage` from
  changes to the authorized image, including plane changes. Cursor modes are hidden,
  embedded (drawn into the copy), and metadata (`SPA_META_Cursor` with the
  cursor image when it changes and its position on every move). A window
  stream renegotiates its size when the window settles at a new size, and
  stops when the window closes; an output stream stops when its output is
  removed.
- **Color.** Frames are sRGB by default, tone mapped from an HDR output.
  A consumer that negotiates BT.2020 with the PQ transfer gets the output's
  HDR frames. Night light never reaches a stream.
- **Restore.** Honor the lifetime requested by `persist_mode` and approved
  by the user. Keep transient choices in memory and persistent choices in
  the [shell state store](shell/shell-configuration-and-control-plan.md#phase-2--shell-state).
  Bind each grant to the requesting application and authorized source.
  Revalidate both on restore. Match an output by its EDID identity and a
  window by a stable compositor identity. An ambiguous or stale match
  requires a new choice. An application ID and title alone cannot identify
  a window. Until the picker lands in Phase 5, exercise grants only in
  the test session and deny requests without authorization.

Gate: in the session lane, with PipeWire, WirePlumber, and xdg-desktop-portal
running inside the test session, a test consumer opens the portal, receives
output, window, and virtual-output streams as DMA-BUFs with a negotiated
modifier and as `MemFd`, sees damage, each cursor mode, a window resize
renegotiated, and the presentation times of frames the display showed; a
restored session starts without a picker; closing the portal session removes
the node and the consumer's next frame fails at once. On the RTX 4070 Ti,
a 4K output streamed at 60 Hz from a 120 Hz display costs the compositor no
CPU copy and less than a millisecond of GPU time per frame. Stop one reader,
move the cursor and continue a second stream on another output. Verify
bounded retention, cursor metadata order and recovery without stale frames
under the [responsiveness protocol](../graphics/render-benchmarking.md#desktop-responsiveness).
Move a shared window off the active workspace, pause the consumer and
restore the window. Check stream progress without physical redraws,
no duplicate callbacks on return and prompt idle after cancellation.

## Phase 5 — Share picker, sharing indicator, and capture exclusion

- **Picker.** The shell's picker shows every output and window as a live
  thumbnail, from small window and output copies, with its application's icon
  and title, grouped as macOS's is; it is navigable by keyboard, carries
  accessibility semantics, and offers to remember the choice when the
  application asked to persist it. The picker never appears in a capture.
- **Indicator.** The compositor reports every capture session, whatever its
  path (portal stream, `ext-image-copy-capture`, `wlr-screencopy`, or a
  control-socket recording), with its client and source, in a watch event.
  Show an indicator throughout capture. Its panel lists each session with
  a Stop button. Stop immediately destroys the stream's node or ends the
  protocol session in the compositor. When [configurable bars](shell/shell-bar-and-widgets-plan.md)
  land, keep the indicator and Stop reachable even with no visible bar.
- **Exclusion.** A window can ask not to be captured: an application through
  NucleusUI's `Window.sharingType = .none`, as `NSWindow.sharingType`, which
  the application host carries to the compositor over a Nucleus surface
  protocol; the shell's picker, its lock screen, and its notifications
  (optionally) by role. A capture never shows an excluded window. While one
  is visible on a captured output, derive the copy from the authorized
  contributors. Recover exposed content and recompute affected filters
  without excluded sources. Never sample an intermediate that already
  contains excluded pixels. End the extra work when the exclusion ends.
- **User exclusions.** Let the user exclude an application or a specific
  window, including ordinary Wayland and Xwayland clients. A rule can
  only tighten application and role protection. Apply it to popups,
  transient dialogs, subsurfaces, cached effects and every mirrored
  appearance. Use a conservative policy when popup ownership is
  ambiguous. Bind a temporary choice to the window generation. Give
  persistent rules a stable application selector. Never treat a match
  as a capture grant.

  On activation invalidate outstanding copies and picker thumbnails,
  end direct capture of the protected window and reject new attempts.
  Rebuild affected output streams with the window absent. Preserve
  local display and interaction. Removing a rule cannot resume a
  terminated session or override a remaining exclusion.

Gate: a shell fixture drives the picker by keyboard and pointer and returns
the chosen source; the indicator appears for each kind of capture session and
its Stop ends each; an excluded window and the picker are absent from output
streams, screenshots, and recordings while present on the display, and the
extra work stops when the window closes. Repeat with an excluded
overlay moving between a hardware plane and a composed group. Change
a user rule with a popup open, a copy in flight and a remembered grant.
Check the first frame after each transition, including a reused window ID,
a shell restart and a direct capture request. Exercise
each [surface host](shell/shell-surface-hosting-plan.md) role against a
known pattern using the existing output capture. Verify the first frame
and replacement, including mixed notification policies, then repeat with
the user-facing screenshot tools in Phase 6. Confirm a persistent choice
survives a shell restart. Check expiry, a reused window title, duplicate
display identities and an attempt by another application to reuse a grant.

## Phase 6 — Screenshots

- **Shell tools.** The shell takes screenshots as macOS does: a shortcut for
  each output, one for a region (with a crosshair, its size, and space to
  switch to window mode), one for a window with its shadow over transparency
  (without it when a modifier is held), and a toolbar with a timer and the save
  location. A floating thumbnail stays for five seconds; dragging it drops
  the file into an application, and a modifier sends the image to the
  clipboard instead of a file.
- **Portal.** `org.freedesktop.impl.portal.Screenshot` serves applications:
  an interactive request opens the same tools, a non-interactive one asks
  permission once per application, and `PickColor` samples a pixel through
  the same capture.
- **Quality.** A screenshot is a frame copy at the output's full resolution,
  read back and encoded on a worker, never on the main actor. It is saved as
  a lossless PNG in the output's color space with its ICC profile embedded,
  so a Display P3 screen stays Display P3. An HDR output's screenshot is a
  16-bit PNG carrying its `cICP` (BT.2020, PQ); the clipboard gets an sRGB PNG
  every application can paste.

Gate: each shortcut produces the right pixels for an output, a region across
two outputs at different scales, and a window with and without its shadow;
wide-gamut and HDR screenshots decode to the displayed colors within a code
through their embedded profile or `cICP`; the portal's interactive,
non-interactive, and color-picking requests pass through a test consumer; a
4K screenshot adds no main-thread time beyond its frame copy.

## Phase 7 — Calls: global shortcuts, remote control, and input sharing

- **Global shortcuts.** `org.freedesktop.impl.portal.GlobalShortcuts` lets an
  application register shortcuts that fire while another window has focus,
  which Discord's push-to-talk needs. The shell confirms each registration
  and lets the user assign or change its keys, reporting conflicts with the
  compositor's binds; the compositor delivers both press and release, so a
  held key holds push-to-talk.
- **Remote control.** `org.freedesktop.impl.portal.RemoteDesktop`, alone or
  with ScreenCast in one session, lets a consumer such as Zoom's remote
  control or RustDesk drive the seat. The compositor hosts an EIS server
  (libeis) and gives each approved session its own devices, which the seat
  treats as input like any other, marked as remote; `ConnectToEIS` hands the
  consumer its socket. The shell asks for approval, the indicator shows
  remote control, and Stop removes the devices at once.
- **Input sharing.** `org.freedesktop.impl.portal.InputCapture` lets a
  software KVM (Deskflow, Input Leap) take the pointer and keyboard when the
  pointer crosses a barrier at an output's edge, over the same EIS server.

Gate: a test consumer registers a shortcut and receives its press and release
while another window has focus; a RemoteDesktop session's pointer and keys
reach a client window through libei, stop the instant Stop is pressed, and
never exist without approval; an InputCapture barrier hands input to the
consumer and returns it on release.

## Phase 8 — Encoded screen recording

The shell records the screen, a region, or a window from the screenshot
toolbar, with the microphone and system audio from PipeWire. Video is encoded
through Vulkan Video (H.264, HEVC, or AV1, as the device offers) from frame
copies that stay on the GPU; a device without a qualified encoder gets an
explicit unsupported result. Audio is synchronized by presentation time at
mux, into fragmented MP4, so a recording interrupted by a crash keeps what it
wrote.

Gate: a sustained recording keeps the output presenting at every refresh,
holds bounded memory, survives its consumer stalling, and produces media
whose video and audio timestamps match the frames' presentation times.

## Phase 9 — Qualify hardware, security, and applications

Exercise protected-content policy, consumer crashes, revocation, and long
recordings in hosted CI. Multi-output capture, direct-scanout transitions,
hotplug, and suspend on physical hardware run as
[seat-tier](../architecture/nucleus-runtime-architecture.md#session-testing) session tests,
where physical DRM and session qualification belong.

Real applications are qualified on the developer's machine against their
current releases: screen and window sharing in Firefox and Chromium (a
browser call), Discord native and under Xwayland, Zoom, and OBS's PipeWire
source; Discord's push-to-talk through global shortcuts; and Zoom's remote
control. An X11 application that captures the root window itself sees only
Xwayland's windows; the supported applications all use the portal, and none
relies on that.

The first copies a recording takes after the GPU sat idle cost 30 to 50 ms
of GPU time at 4K, against 0.7 ms once it is busy: a system trace shows the
GPU still at its idle performance state then. Qualification measures a
recording's copies once the
[render concurrency and presentation pipeline plan](../graphics/render-concurrency-and-presentation-pipeline-plan.md)
keeps the GPU's clocks up across motion.
