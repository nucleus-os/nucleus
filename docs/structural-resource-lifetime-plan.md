# Structural resource lifetime plan

Status: active. Phase 1 is next, after Phases 5 through 7 of the
[presentation clock plan](presentation-clock-plan.md).

## Invariant

Ownership enforces every resource's lifetime. An object that uses a parent
resource retains that parent, so no order of releases can destroy a parent
before its children. This covers:

- a Vulkan device child, and every Graphite object;
- a GBM buffer object, and a DRM framebuffer, syncobj, or GEM handle;
- a `VkSurfaceKHR` over a Wayland surface;
- a Wayland protocol object over its global.

Releasing the root of a graph releases the graph correctly, from any state it
can reach, including a failed bring-up and a thrown error.

Explicit lifecycle methods exist only for transitions that are visible outside
the process and have their own protocol: disabling CRTCs, revoking a DRM device
when the session pauses or loses it, disconnecting a Wayland client, and ending
Xwayland. None of them frees memory or a handle. A lifecycle step that callers
must remember in order does not exist.

`unowned` appears only where the referent strictly owns the referrer and
nothing else retains the referrer. Components that depend on siblings receive
those siblings as strong constructor dependencies in one direction. A reference
against that direction is `weak` and handles absence.

## State today

The renderer, compositor, window client, and shell manage lifetime by
convention:

- **Raw parent handles.** Device children hold the raw `VkDevice`:
  - `VkOwned`, `VkOwnedImageBox`, and `ClientAcquireSemaphore`, whose doc
    claims it keeps the device alive;
  - `SwapchainPresenter`'s frame slots and generations;
  - DRM render syncs, scanout slot images, and capture backings.

  Graphite's objects retain the Graphite context's implementation, and nothing
  retains the device under it. GBM buffer objects hold the raw `gbm_device`,
  and DRM framebuffers and syncobjs hold the raw DRM descriptor.
  `VulkanSurface` retains the Vulkan instance but not the Wayland surface it
  was created over.
- **Ordered teardown in composition roots.** These roots each encode a release
  order as a sequence of calls, a precondition, or stored-property declaration
  order:
  - `CompositorBringup.teardown()`;
  - `DRMScanoutPresenter.shutdown()` and `OffscreenPresenter.shutdown()`,
    each followed by `CompositorRenderer`'s resource and device teardown;
  - `RenderGPU`'s three-step protocol;
  - the window-client render engine's `shutdown()`;
  - `NucleusDesktopHost`;
  - the shell's roughly twenty-five steps in `ShellHost+Lifecycle`.

  About fifteen classes need an explicit teardown call, and seven of them
  have no deinit that does that work. After `teardown()`, `VulkanRenderGPU`
  still exposes its device and queue handles.
- **`unowned` back-references.** There are 68, 57 of them in the compositor's
  Wayland runtime:
  - 21 drivers hold `unowned let host: RouterHost`;
  - about 25 protocol objects reference their manager or global this way;
  - siblings such as `DRMOutputBackend`, `DisplayFrameDemand`, and
    `OutputTopology` hold `unowned` references to the server.
- **Defects so far.** This model produced the window-client teardown trap and
  NVIDIA's crash on a recorder that outlived its device. It also leaves the
  window-client engine able to destroy the device before its swapchains.

The pattern the invariant generalizes already exists in places:

- `WaylandClientConnectionLifetime`, which every client proxy retains;
- `WaylandGlobal`'s display owner;
- `VulkanInstanceLifetime`, which `VulkanSurface` retains;
- Graphite's internal `shared_ptr` chain;
- the `~Copyable` leaf owners.

## Phase 1 — Make the Vulkan device a retained lifetime

- **Lifetime types.** `VulkanInstanceLifetime` and a new
  `VulkanDeviceLifetime` live in `swift-vulkan` beside `VkOwned`.
  - The device lifetime owns the `~Copyable` `DeviceOwner` and retains the
    instance lifetime.
  - Its deinit waits for the device to go idle, then destroys it. That idle
    wait is the device's one release barrier.
- **Device children.** `VkOwned` and `VkOwnedImageBox` retain the device
  lifetime in place of a raw `VkDevice`, and so do `ClientAcquireSemaphore`,
  `SwapchainPresenter`, its frame slots and generations, DRM render syncs,
  scanout and capture images, and imported client images.
- **Graphite.** `GraphiteContext::Impl` holds the device lifetime as a
  retained reference passed from Swift with its release function, so the
  `skgpu::graphite::Context` and every recorder, surface, upload texture, and
  wrapped image that shares the implementation keep the device alive. An
  image that wraps a façade-owned backend allocation retains that allocation
  through `Image::Impl::owner`.
- **`VulkanRenderGPU`.** It loses `teardown()`, `teardownDevice()`, and its
  stored copies of device, queue, and instance handles; it reads them through
  the lifetimes. `RenderGPU`'s ordered-teardown requirement is deleted.
  `RenderCore` releases its frame driver, image resources, and client images
  in its deinit, and its `shutdown` entry points survive only where a caller
  needs a GPU-idle point before continuing.
- **The window client.** The engine's `shutdown()` is deleted, and releasing
  the engine releases presenters, then images, then Graphite, then the
  device, by ownership.
- **Metal.** `MetalRenderGPU` signals its producers' release events in its
  deinit and keeps the same order Vulkan does: client resources, then the
  context.

Gate:

- **Adversarial release order.** Tests drop a GPU owner first while swapchain
  presenters, imported client images, Graphite recorders, surfaces, upload
  textures, and acquire semaphores are alive, then drop the rest in each
  order. They also drop a `RenderCore` after a thrown frame error. Each runs
  with the Khronos validation layer reporting zero errors.
- `collider test gpu-headless`, `collider test gpu-drm.linux-x86_64`, and the
  macOS renderer lanes pass.

## Phase 2 — Make GBM and DRM objects retain their devices

- **GBM.** `GbmDeviceLifetime` owns the `gbm_device` and retains the DRM
  descriptor's owner. Every buffer object retains it: scanout slots, cursor
  buffers, and client scanout imports.
- **DRM.** `DrmFramebuffer`, GEM handle tables, and syncobjs retain the DRM
  descriptor's owner, never a raw `Int32`. `DrmSyncobj`, which nothing uses,
  is deleted.
- **Ownership and revocation are separate.** `DrmDeviceLifetime` today is a
  revocation token that does not own. It splits into an owner of the
  descriptor and the session's revocation state. Revocation stops new work and
  is checked before KMS calls. Release still follows ownership.
- **Deinit does the releasing.** `CompositorRenderer`, `DRMScanoutPresenter`,
  `OffscreenPresenter`, `RenderOutputBinding`, and `DrmCursorPlane` release in
  their deinits; a presenter retains its renderer.
  `shutdown()` keeps only the KMS transition: one atomic commit that disables
  the outputs. Its preconditions are deleted, along with the stored raw
  `gbmHandle`. A partial bring-up releases correctly by ownership.

Gate:

- **Release from every state.** Tests release a presenter after a partial
  bring-up, after a device-loss revocation, and with buffers queued for flip,
  and see no crash and no leaked descriptor, buffer object, or framebuffer.
  The process's descriptor count and the driver's buffer count return to
  their starting values.
- `collider test gpu-drm.linux-x86_64` passes, and a session from a seat
  starts and exits cleanly.

## Phase 3 — Make window-client and shell surfaces own their parents

- **Surfaces retain what they're built on.** A `VulkanSurface` created over a
  Wayland surface retains that surface's proxy, and through it the client
  connection's lifetime. A `SwapchainPresenter` retains its `VulkanSurface`
  and the device lifetime. Releasing a scene controller, a layer surface, or
  a lock surface destroys its swapchain, then its `VkSurfaceKHR`, then its
  Wayland objects, by ownership.
- **Ordered teardown goes.** `NucleusDesktopHost`'s ordered teardown and
  `NucleusLinuxHost.shutdown()` are deleted. `ShellHost+Lifecycle`'s steps
  reduce to its protocol actions: ending the session lock and releasing
  layer surfaces the compositor must see destroyed first.
- **Back-references become weak.** `LinuxSceneController`'s `unowned host`
  becomes an injected dependency on the renderer and the window factory.

Gate:

- **Release in any order.** Tests release the host, a scene controller, and
  each shell surface type in every order, with validation reporting zero
  errors and the fixture compositor reporting no protocol error.
- **No explicit shutdown.** The Linux host presentation test exits without
  calling a shutdown method.
- The window-client and shell lanes pass.

## Phase 4 — Give the compositor's Wayland runtime dependencies, not a root

- **Drivers.** Each of the 21 drivers that holds `unowned host: RouterHost`
  receives the objects it uses as strong constructor dependencies: server,
  compositor, seat, scene feeder, input host, or Xwayland host.
  - Their dependency graph is a DAG. A driver that must call against it, such
    as input dispatch calling into the seat that dispatches to it, holds a
    `weak` reference and treats absence as shutdown.
  - `RouterHost` becomes a composition root with no back-references, and its
    release order follows from the DAG.
- **Protocol objects.** Each protocol object retains the manager or global
  that created it, as `WaylandGlobal` retains its display. Managers track
  their resources weakly or remove them on destroy, as they do today.
  - This covers about 25 references: xdg surfaces, output management,
    foreign toplevel, workspaces, security context, decoration, cursor shape,
    activation, foreign, and data control.
  - A client destroyed after its global's owner was released is then safe by
    construction.
- **Xwayland and the listeners.** `XwaylandXWM` disconnects xcb in its deinit.
  `XwaylandHost` and `XwaylandDisplay` release theirs the same way, and
  `SecurityContextListener` closes its descriptors in its deinit. Their
  explicit `shutdown()` calls remain only where the X server's process
  lifecycle requires them.
- **The scene feeder.** `SceneFeeder` stops needing `shutdown()` before the
  renderer goes away: the render service it uses is a strong dependency.

Gate:

- **Release mid-operation.** Tests release the Wayland runtime with clients
  connected mid-drag, mid-selection-transfer, mid-lock, with Xwayland running,
  and with security contexts listening.
- **Sanitizers.** These tests run under the address and undefined-behavior
  sanitizer lanes, with no trap and no sanitizer report.
- The Wayland conformance and integration suites pass.

## Phase 5 — Reduce the composition roots to protocol actions

- **Dependencies.** `DRMOutputBackend`, `DisplayFrameDemand`, `OutputTopology`,
  and the policy's binding resolver and cursor theme service take their
  dependencies through their constructors.
- **The render service.** It becomes a strong dependency of the server; the
  service holds no reference back. Syncobj and buffer releases can then never
  silently become no-ops.
- **`CompositorBringup.teardown()` and `CompositorRuntime`** reduce to the
  protocol actions, in order:
  1. stop accepting clients;
  2. disconnect clients;
  3. end Xwayland;
  4. disable outputs;
  5. revoke the DRM device.

  Releasing the `Desktop` composition then frees everything.
- **The shell's host** follows the same rule.
- **The durable rules** move into the
  [runtime architecture](nucleus-runtime-architecture.md): ownership direction,
  where `unowned` and `weak` may appear, lifetime types for parent resources,
  and the protocol-action-only lifecycle. This plan completes.

Gate:

- **Release mid-operation.** Compositor bring-up and runtime tests release the
  graph after a failed bring-up at each stage, after device loss, and mid-frame.
- The sanitizer lanes, the `NucleusCompositor*` lanes, the shell lanes,
  `collider test gpu-drm.linux-x86_64`, and a session from a seat pass.
