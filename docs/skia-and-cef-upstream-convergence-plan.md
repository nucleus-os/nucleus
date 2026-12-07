# Skia and CEF upstream convergence plan

Status: active.

## Invariant

Nucleus builds Skia and CEF from upstream releases. It carries a downstream
change only when a Nucleus consumer needs it and upstream lacks it, and every
such change is a commit in a `nucleus-os` fork that is submitted upstream and
deleted once an upstream release carries it.

- **Core Skia.** `core/third-party/skia` is an unmodified commit on Skia's
  newest `chrome/mNNN` milestone branch, fetched from Skia's canonical
  repository. It tracks Skia's milestones on its own: CEF's Chromium selects
  its own Skia through `DEPS`, and the two need not agree.
- **CEF.** CEF is an upstream CEF release branch and the Chromium release that
  branch names. CEF's own patch set is part of CEF's source preparation: the
  host runs `cef/tools/patcher.py` in the pass that already runs
  `cef/tools/translator.py`, exactly as CEF's `tools/gclient_hook.py` does, so
  the prepared tree stays a pure function of pinned inputs. Collider never
  applies a patch Nucleus authored.
- **The embedding contract.** Applications render web content through CEF's
  windowless mode. They set `shared_texture_enabled` and
  `external_begin_frame_enabled`, import the DMA-BUF planes `OnAcceleratedPaint`
  delivers into their own Vulkan device, copy within the callback as
  `cef_render_handler.h` requires, and drive frames with
  `SendExternalBeginFrame`. Chromium runs its upstream GPU defaults; Nucleus
  imposes no renderer policy inside Chromium.

## Starting state

| Repository | Nucleus commits | Disposition |
|---|---|---|
| `nucleus-os/skia`, core branch | `8700275051` explicit Vulkan subpass dependencies | dropped in Phase 1 |
| `nucleus-os/skia`, Chromium side | `7a1f4f5375` backdrop replacement | dropped in Phase 2 |
| `nucleus-os/cef` | `62c63abd33`, `df94f844ce`, `dd5e97f5a1`, `2c5142deaf` | dropped in Phase 2 |
| `nucleus-os/angle` | CEF's `angle_commit_config.patch`; `213d799999` | dropped in Phase 2 |
| `nucleus-os/dawn` | CEF's `dawn_dxil_redist.patch`; `c1c7a69723` | dropped in Phase 2 |
| `nucleus-os/v8` | CEF's `v8_build.patch` | dropped in Phase 2 |
| `nucleus-os/chromium` | CEF's patch set (`9783ac585e`); `aaabe4d155`, `82afae87a5`, `7082eae20d`, `c57249ba0a`, `b3e5216f90`, `9d05cfd2d4` | two fixes kept in Phase 2; deleted in Phase 3 |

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

Two changes fix defects an embedding application hits, and both are present at
158:

1. **Windowless scale on Wayland.** When the Ozone platform supports per-window
   scaling, `RenderWidgetHostViewBase::UpdateScreenInfo` replaces the screen's
   device scale with
   `GetPreferredScaleFactorForView(GetNativeView()).value_or(1.0f)`. A
   windowless view has no native view, so every windowless browser on Ozone
   Wayland renders at scale 1.
2. **External BeginFrame reply after GPU-process loss.**
   `Compositor::RequestNewLayerTreeFrameSink` resets
   `external_begin_frame_controller_`, dropping a pending reply without running
   it. CEF clears its pending BeginFrame state only in that reply, so frames
   stop after the GPU process is lost.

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

## Phase 2 — CEF on its newest release branch through CEF's patcher

`chromium/source.lock.json` selects the newest CEF release branch and the
Chromium release it names. Its `cef` entry is upstream
`chromiumembedded/cef`. Its `chromium` entry is `nucleus-os/chromium` holding
exactly the two fixes above on that Chromium release's commit. ANGLE, Dawn,
Skia, and V8 leave the lock: Chromium's `DEPS` selects them and the host fetches
them from upstream, and the fork remote list in `ChromiumColliderRecipe.swift`
shrinks to Chromium.

`ChromiumSourceAction` runs `cef/tools/patcher.py` after `translator.py`. The
CEF product qualification plan's invariant states the rule this plan's
invariant gives.

Each fix lands with a unit test in its upstream test target, `content_unittests`
for the scale and `compositor_unittests` for the reply, and is submitted to
Chromium. The focused CEF test lane runs exactly those tests in place of the
Ozone presenter suites, which leave with the presenter.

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
- Phase 4 replaces Ozone Wayland presentation with windowless rendering: DMA-BUF
  import into an application's Vulkan device, external BeginFrames, fractional
  scale, and GPU-process loss.
- Phase 4 also decides three questions with measurements:
  - **Hybrid GPUs.** Whether Chromium and the importing application select the
    same GPU on hybrid-GPU machines.
  - **Copy cost.** Whether copying within `OnAcceleratedPaint` costs enough
    UI-thread time to justify zero-copy, through the frame-holding model of CEF
    pull request 4358 rather than the removed fence API.
  - **Transparency.** Whether transparent pages with `backdrop-filter`
    composite with correct alpha.

Phase 3 of [Chromium source materialization](chromium-source-materialization-plan.md)
resumes with this move.

Upstream receives reports for the defects the audit found but no Nucleus path
needs:

- **ANGLE:**
  - Linux DMA-BUF import without `VK_EXT_queue_family_foreign` enabled.
  - Swapchain-dependent extensions enabled without `VK_KHR_swapchain`.
- **Dawn:** DMA-BUF import never using a dedicated allocation.
- **Chromium:**
  - `GetDawnModifierMap` reaching `ToDawnFormat`'s `NOTREACHED`.
  - `OzoneImageBacking` not counting Graphite as a write stream.
  - Dawn's Ozone begin-access layout (crbug 330385376).

The `nucleus-os/cef`, `nucleus-os/angle`, `nucleus-os/dawn`, `nucleus-os/v8`,
and `nucleus-os/skia` repositories are deleted.

Gate: both architectures' CEF distributions build from the new lock; the
external CEF consumer cross-compiles and links for both; the focused tests
pass; the lock and Chromium's `DEPS` name no `nucleus-os` repository other than
`nucleus-os/chromium`; and protected-main verification passes.

## Phase 3 — Retire the Chromium fork

Once the Chromium release of the newest CEF release branch carries both fixes,
directly or through CEF's patch set, the lock moves to that branch and names
upstream Chromium. `nucleus-os/chromium` is deleted. The lock's fork fields
(`upstreamCommit`, `upstreamRemote`) and the ancestor validation in
`ChromiumSourceAction` leave with their tests, because no fork remains to
validate.

Gate: the lock names only upstream repositories, and protected-main
verification passes.
