# CEF qualification plan

Status: deferred until the Nucleus engine adopts CEF. No package or Swift
target consumes CEF, so nothing delivered depends on this qualification.

## Invariant

Nucleus embeds CEF's official binary distribution and builds no Chromium.
`cef/distribution.json` pins one CEF release: its version, the CEF and Chromium
commits its README states, and for Linux arm64, Linux x86_64, and macOS arm64
the minimal distribution's SHA-1 from CEF's index and its SHA-256. The `cef`
component acquires each archive on the host by SHA-256 and checks that its
README names both pinned commits. It packages each distribution without
SwiftShader, strips debug information from the Linux `libcef.so`, and checks
that `libcef.so` needs only the declared host libraries and the target's
loader. Then it links an external consumer against every package: on Linux in
the native builder for each architecture, and on macOS on the host, where the
consumer also runs. Every protected-main sweep repeats that artifact
qualification.

Web content is limited to open codecs. CEF's official builds enable Widevine
but not proprietary codecs, so VP8, VP9, AV1, Opus, Vorbis, FLAC, and MP3 play,
while H.264 and AAC do not. An application that must play arbitrary MP4 video
from the web is outside this contract. That covers application and game UI,
sign-in and payment pages, content the application serves itself, YouTube,
and WebRTC.

The Linux package needs host-owned desktop libraries beyond Wayland: the X11
client libraries, CUPS, ATK, ALSA, and NSS. No X server is needed.

## Phase 1 — Qualify live CEF

Run the external consumer on the real runner with windowless rendering and
exercise:

- startup, the sandbox, and shutdown without leaked processes;
- DMA-BUF import of accelerated frames into the application's Vulkan device,
  with explicit synchronization;
- fractional scale with `WaylandFractionalScaleV1` disabled;
- frame delivery across renderer and GPU-process loss and restart;
- whether Chromium and the importing application select the same GPU on
  hybrid-GPU machines;
- whether copying within `OnAcceleratedPaint` costs enough UI-thread time to
  matter;
- whether transparent pages with `backdrop-filter` composite with correct
  alpha;
- accelerated video decode, WebGL, and WebGPU.

Gate: CEF sustains its GPU path and process boundaries without CPU rendering,
implicit-synchronization fallback, or leaked processes and resources.

## Phase 2 — Close the plan

Move the qualified embedding rules into [`cef/README.md`](../cef/README.md) and
the engine's embedding contract, and remove this plan.
