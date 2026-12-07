# Skia and CEF upstream convergence plan

Status: active.

## Invariant

Nucleus builds Skia and CEF from unmodified upstream releases. A need upstream
does not meet is met through configuration or in Nucleus's own code, never by
changing Skia, Chromium, or CEF.

- **Core Skia.** `core/third-party/skia` is a commit on Skia's newest
  `chrome/mNNN` milestone branch, fetched from Skia's canonical repository. It
  tracks Skia's milestones on its own: CEF's Chromium selects its own Skia
  through `DEPS`, and the two need not agree.
- **CEF.** CEF is an upstream CEF release branch and the Chromium release that
  branch names. CEF's own patch set is part of CEF's source preparation: the
  host runs `cef/tools/patcher.py` in the pass that already runs
  `cef/tools/translator.py`, exactly as CEF's `tools/gclient_hook.py` does, so
  the prepared tree stays a pure function of pinned inputs. No `nucleus-os`
  repository takes part in the build.
- **The embedding contract.** Applications render web content through CEF's
  windowless mode:
  - They set `shared_texture_enabled`.
  - They import the DMA-BUF planes `OnAcceleratedPaint` delivers into their own
    Vulkan device, copying within the callback as `cef_render_handler.h`
    requires.
  - CEF paces frames itself at `windowless_frame_rate`, set to the display's
    refresh rate. `external_begin_frame_enabled` stays off.
  - CEF starts with `--disable-features=WaylandFractionalScaleV1`.
  - Chromium runs its upstream GPU defaults; Nucleus imposes no renderer policy
    inside Chromium.

## Starting state

| Repository | Nucleus commits | Disposition |
|---|---|---|
| `nucleus-os/skia`, core branch | `8700275051` explicit Vulkan subpass dependencies | dropped in Phase 1 |
| `nucleus-os/skia`, Chromium side | `7a1f4f5375` backdrop replacement | dropped in Phase 2 |
| `nucleus-os/cef` | `62c63abd33`, `df94f844ce`, `dd5e97f5a1`, `2c5142deaf` | dropped in Phase 2 |
| `nucleus-os/angle` | CEF's `angle_commit_config.patch`; `213d799999` | dropped in Phase 2 |
| `nucleus-os/dawn` | CEF's `dawn_dxil_redist.patch`; `c1c7a69723` | dropped in Phase 2 |
| `nucleus-os/v8` | CEF's `v8_build.patch` | dropped in Phase 2 |
| `nucleus-os/chromium` | CEF's patch set (`9783ac585e`); `aaabe4d155`, `82afae87a5`, `7082eae20d`, `c57249ba0a`, `b3e5216f90`, `9d05cfd2d4` | dropped in Phase 2 |

Core Skia is at `chrome/m152`; the newest milestone branch is `chrome/m160`.
CEF is at branch 7977 on Chromium 152.0.7977.54; the newest release branch is
8127 on Chromium 158.0.8127.108.

## Why each change goes

### Core Skia render-pass dependencies

`8700275051` adds an incoming and an outgoing `VK_SUBPASS_EXTERNAL` dependency
to every Graphite render pass, for recordings split across passes by atlas
uploads. Graphite already orders those passes:

- `VulkanCommandBuffer::beginRenderPass` calls `setup_texture_layouts` for
  every pass (`VulkanCommandBuffer.cpp:1028`), which records a barrier on the
  color attachment from `COLOR_ATTACHMENT_OUTPUT`/`COLOR_ATTACHMENT_WRITE` to
  `COLOR_ATTACHMENT_OUTPUT`/`COLOR_ATTACHMENT_READ|WRITE` (`:826-838`), and
  submits it before `vkCmdBeginRenderPass` (`:1092-1095`).
- `VulkanTexture::setImageLayoutAndQueueIndex` skips a barrier only for
  read-only layouts (`VulkanTexture.cpp:264-270`), so an attachment that stays
  in `COLOR_ATTACHMENT_OPTIMAL` still receives one.
- Color attachments enter and leave every pass in `COLOR_ATTACHMENT_OPTIMAL`
  (`VulkanRenderPass.cpp:192-193`), so no implicit transition needs an external
  dependency, and every later sampled, transfer, or present use records its own
  barrier from that layout.

### The Chromium stack

Every Nucleus commit was read against Chromium 152 and 158, CEF 7977 and 8127,
and ANGLE, Dawn, and Skia `main`. CEF's windowless views set a null accelerated
widget (`libcef/browser/osr/render_widget_host_view_osr.cc:257`), so Viz selects
its offscreen output device and never reaches Ozone presentation.

- **Served the deleted browser and Noctalia.** The Wayland buffer-queue
  presenter (`7082eae20d`), backdrop replacement (Skia `7a1f4f5375` and its
  `SkiaRenderer` consumer), Wayland host render-node and syncobj selection,
  NVIDIA VA-API environment setup, the standalone-build `ENABLE_CEF` gates, and
  vertical tabs.
- **Policy.** `ChromeMainDelegate`, which CEF runs, forces Wayland, ANGLE on
  Vulkan, and Graphite on Dawn's Vulkan backend and aborts on anything else, so
  it would bind every CEF host to Nucleus's renderer choice. Overlay scrollbars
  by default and the refusal of implicit-modifier scanout buffers are the same
  kind of choice.
- **Graphite, Dawn, and ANGLE-on-Vulkan enablement.** Reached only under that
  policy. ANGLE's render-node selection duplicates
  `EGL_PLATFORM_ANGLE_VULKAN_DEVICE_UUID_ANGLE`, and its enum values `0x34F9`
  and `0x34FA` now collide with ANGLE `main`. Dawn's P010 import and per-plane
  file descriptors serve Graphite video decode.
- **Zero-copy export.** The export ring (`aaabe4d155`) and CEF's fences, slots,
  epochs, and timed BeginFrame (`62c63abd33`) replace upstream's single GPU
  copy. Upstream already delivers a frame only after its GPU work completes, on
  8127 for native-handle captures too (Chromium `3cd7aa2606`), so the acquire
  fence adds nothing. The CEF change inserts fields into the middle of
  `cef_accelerated_paint_info_common_t` and regenerates every API hash, which
  breaks the ABI for every stock client.
- **Fixed upstream.** The BeginFrame NAK frame ID (`18ac658eb4`), BeginFrame
  timing defaults and overlapping requests (`ff683da24d`, `098737ac43`), and the
  windowless menu X11 guard (`de15d404c9`).
- **No effect.** The `ECHILD` branch in `kill_posix.cc` returns what the
  existing path returns, and the log it suppresses is compiled out.
- **Build tooling.** SwiftShader removal from the distribution (`dd5e97f5a1`)
  and `make_distrib.py --release-build-dir` (`2c5142deaf`); Phase 2 replaces
  both inside Collider.

Two Chromium defects remain at 158, and the embedding contract avoids both
paths:

- **Windowless scale on Wayland.** `RenderWidgetHostViewBase::UpdateScreenInfo`
  replaces the device scale with
  `GetPreferredScaleFactorForView(GetNativeView()).value_or(1.0f)` whenever the
  Ozone platform reports per-window scaling. A windowless view has no native
  view, so the scale becomes 1.
  - Wayland reports per-window scaling only after binding `fractional_scale_v1`
    (`ozone_platform_wayland.cc:424-429`, `fractional_scale_manager.cc:28-48`).
    That binding is gated on the `WaylandFractionalScaleV1` feature.
  - With the feature disabled, the scale is the one CEF's
    `GetNewScreenInfosForUpdate` takes from the application's `GetScreenInfo`
    (`render_widget_host_view_osr.cc:795-805`).
  - A windowless browser presents no Wayland surface, so it loses nothing.
- **External BeginFrames after GPU-process loss.**
  `Compositor::RequestNewLayerTreeFrameSink` resets the external BeginFrame
  controller and drops a pending reply. CEF clears its pending request only in
  that reply (`render_widget_host_view_osr.cc:1084-1090`), so externally driven
  frames stop for good. CEF's own pacing, a timer at `windowless_frame_rate`
  (`:1858-1873`), issues no request that can be stranded.

## Phase 1 — Core Skia on M160, unmodified

Status: active. Begins once Phase 1 of the Linux stock toolchain plan is
complete, because both change how Skia builds on Linux.

`core/third-party/skia` points at `https://skia.googlesource.com/skia.git` at
the head of `chrome/m160`, and its `.gitmodules` entry loses the fork URL and
branch. `core/swift/Sources/NucleusSkiaGraphite/cxx/Graphite.cpp` drops the
`apiVersion` argument `VulkanAMDMemoryAllocator::Make` no longer takes; that
is the only declaration change among the 68 Skia headers the bridges include.
Every GN argument the core recipe passes exists at M160, and the recipe reads
Skia's own `DEPS`, so the new third-party pins follow. The
[Swift target SDK and Skia qualification plan](swift-sdk-and-skia-qualification-plan.md)
and the Skia row of the [build input currency plan](build-input-currency-plan.md)
describe the upstream commit in the same change.

Gate: the render SDK builds and its tests pass for macOS/arm64, Linux/arm64,
Linux/x86_64, and Android/arm64; one Linux Graphite run with the Khronos
validation layer's synchronization validation enabled reports no hazard across
text rendering that interleaves atlas uploads with drawing; and protected-main
verification passes.

## Phase 2 — CEF on its newest release branch, unmodified

`chromium/source.lock.json` selects the newest CEF release branch and the
Chromium release it names, from upstream `chromiumembedded/cef` and upstream
Chromium. ANGLE, Dawn, Skia, and V8 leave the lock: Chromium's `DEPS` selects
them and the host fetches them from upstream. The lock's fork fields
(`upstreamCommit`, `upstreamRemote`) are removed, along with the fork remote list
in `ChromiumColliderRecipe.swift` and the ancestor validation in
`ChromiumSourceAction` and their tests.

`ChromiumSourceAction` runs `cef/tools/patcher.py` after `translator.py`. The
CEF product qualification plan's invariant states the rule this plan's
invariant gives.

The CEF test lane's Ozone presenter suites leave with the presenter. The lane
keeps the external CEF consumer.

Packaging stops depending on CEF commits:

- The CEF GN arguments drop `enable_swiftshader=false`,
  `enable_swiftshader_vulkan=false`, and `angle_enable_swiftshader=false`.
  `make_distrib.py` lists `libvk_swiftshader.so` and `vk_swiftshader_icd.json`
  as required Linux paths that `--allow-partial` does not waive. The existing
  removal in `CEFArtifactActions.swift` keeps them out of the published
  distribution.
- `make_distrib.py` reads the build from `src/out/Release_GN_<cpu>` beneath the
  real path of its own checkout. The source image carries those directories
  empty, and the artifact container mounts the CEF output workspace on them.

The [CEF product qualification plan](chromium-cef-product-qualification-plan.md)
is rewritten for the windowless contract as part of this phase:

- Phase 2 requires SwiftShader's absence from the distribution rather than
  from the build.
- Phase 4 replaces Ozone Wayland presentation with windowless rendering:
  - DMA-BUF import into an application's Vulkan device;
  - fractional scale under the disabled `WaylandFractionalScaleV1`;
  - frame delivery across GPU-process loss.
- Phase 4 also decides three questions with measurements:
  - **Hybrid GPUs.** Whether Chromium and the importing application select the
    same GPU on hybrid-GPU machines.
  - **Copy cost.** Whether copying within `OnAcceleratedPaint` costs enough
    UI-thread time to matter.
  - **Transparency.** Whether transparent pages with `backdrop-filter`
    composite with correct alpha.

Phase 3 of [Chromium source materialization](chromium-source-materialization-plan.md)
resumes with this move.

All seven `nucleus-os` forks in the starting state are deleted:
`nucleus-os/chromium`, `nucleus-os/cef`, `nucleus-os/angle`, `nucleus-os/dawn`,
`nucleus-os/v8`, and `nucleus-os/skia` (which holds both the core branch and the
Chromium-side commit).

Gate: both architectures' CEF distributions build from the new lock; the
external CEF consumer cross-compiles and links for both; the lock and
Chromium's `DEPS` name no `nucleus-os` repository; and protected-main
verification passes.
