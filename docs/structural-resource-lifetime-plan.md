# Structural resource lifetime plan

Status: complete. Its durable rules live in the
[runtime architecture](nucleus-runtime-architecture.md#resource-lifetime).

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

Every resource lifetime is structural: Vulkan and Graphite, GBM and DRM, the
window client and shell, the compositor's Wayland runtime, and its composition
roots. Two `unowned` references remain in the tree, both in core where the
referent owns the referrer.

## Phase 1 — Make the Vulkan device a retained lifetime (complete)

Achieved state:

- **Lifetime types.** `swift-vulkan` owns `VulkanInstanceLifetime` and
  `VulkanDeviceLifetime`; `InstanceOwner` and `DeviceOwner` are gone. The
  device lifetime owns the device and its graphics queue and retains the
  instance; its deinit waits for the device to go idle, then destroys it.
  With validation on, the instance also owns a debug-utils messenger that
  counts the layer's errors and warnings in a `VulkanValidationReport` and
  logs each one.
- **Device children.** `VkOwned` retains the device lifetime, and the
  device-child constructors are its methods. `ClientAcquireSemaphore`,
  `DrmRenderSync`, imported client, scanout, and capture images, and the
  swapchain presenter's frame slots retain it; each swapchain generation
  retains the device and its `VulkanSurface`.
- **Graphite.** `GraphiteContext::Impl` holds the device lifetime as a
  retained owner, declared first so it is destroyed last; `reset()` is
  deleted. An image retains the upload texture, recorder, or surface it was
  made through, and a recording retains its recorder, each declared before
  the Skia object it guards.
- **Teardown APIs.** `VulkanRenderGPU` holds one `device` and its deinit only
  waits for its queue. `RenderGPU.teardown()`, `RenderCore.teardownDevice()`,
  `CompositorRenderer.teardownDevice()`, `SwapchainPresenter.teardown()`, the
  window-client engine's and Android's `shutdown()` are deleted. The engine's
  deinit stops its frame clocks and returns external images to their
  producers. `RenderCore.shutdownRenderResources()` survives for the
  compositor, which signals every client buffer's release point at shutdown.
- **Metal.** `MetalRenderGPU`'s deinit waits for its queue and returns every
  client frame to its producer; Graphite's context retains the device and
  queue.

Gate evidence: `GPUReleaseOrderTests` brings up a render core with the
Khronos validation layer, leaves Graphite work in flight, and releases the
core, a recorder, surface, upload texture, snapshot image, and device fence in
six orders, with the GPU's owner first, last, and interleaved. On the RTX 4070
Ti (`gpu-drm`) it adds a render semaphore and the acquire semaphore imported
from its sync_file, which lavapipe cannot export. Two more orders release
after the core replaces its Graphite context, the core's failure path: it has
no thrown frame error. Every case reports zero validation errors and sees the
device and instance end with the last object; a companion test proves the
report counts an error the layer finds. The test found that an image released
last freed its texture after its owner had destroyed the allocator, now fixed
by the member order above. Swapchain presenters need a WSI surface and are
covered by the window-client lanes. `vulkan-validationlayers` is declared in
the Linux role and provided to both GPU lanes. `gpu-headless`, `gpu-drm`, the
renderer, compositor, window-client, shell, and Linux host lanes, the Android
host build, and the macOS `apple-gpu` and renderer lanes pass.

## Phase 2 — Make GBM and DRM objects retain their devices (complete)

Achieved:

- **The descriptor has one owner.** `DrmDeviceLifetime` owns the DRM
  descriptor and closes it in its deinit, through the seat for the primary
  node. The renderer adopts the node at bring-up, so a failed bring-up closes
  it too. `GbmDeviceLifetime` retains it; `GbmBuffer`, `DrmFramebuffer`, a
  client scanout import's `GemHandle`s, and `DrmSyncobjTimeline` retain their
  devices and release themselves in their deinits.
- **Syncobj timelines are objects.** A `RenderSyncPoint` holds its timeline,
  so a point a surface committed keeps the timeline alive after the client
  destroys the protocol object, and still signals after the renderer is gone.
  `DrmSyncobj` and the handle-based `destroySyncobjTimeline` are deleted.
- **Revocation state is deleted, not split.** Ownership makes every
  destructor safe, because the descriptor cannot close before its users, and
  the backend's state already stops new KMS work. `DrmOutput.deviceLost`, the
  presenters' `shutdown()` methods, `shutdownAfterDrmDeviceLoss`,
  `revokeDrmDevice`, and `releaseBindingsAfterDrmDeviceLoss` are deleted.
- **Deinit does the releasing.** The presenters wait for the GPU and detach
  their outputs in isolated deinits, and the renderer signals every pending
  client release point in its own. `ScanoutBuffer` replaces
  `DRMScanoutBufferAllocation` and the core's `OutputBufferOwner`.

Gate evidence:

- `gpuDRM_releasesFromEveryStage` brings a renderer up on the RTX 4070 Ti's
  render node with validation, stops after the renderer, the presenter, an
  attached output, a frame in flight, or an imported client timeline with a
  held release point, and releases presenter-first and renderer-first. In
  all ten cases the renderer, Vulkan device, instance, and node owner end,
  the process's descriptors return to their count, and validation reports no
  error. A presenter that leaks its GBM device fails eight of them.
- Each case runs in its own process: NVIDIA's driver lists its GPU for only
  about eleven instances in a process without an X display
  ([the fault](linux-build-toolchain-faults.md#nvidia-stops-listing-its-gpu-after-eleven-instances)).
- Every compositor, window-client, shell, and Linux host lane passes, with
  `gpu-headless`, `gpu-drm`, and `gpu-loader`; the Android host builds; and
  the Mac's `NucleusRendererTests` and `apple-gpu` lanes pass.
- Not covered by a lane: buffers queued for a KMS flip need DRM master, so
  releasing with flips pending, and a session starting and exiting from a
  seat, remain for a seat run.

## Phase 3 — Make window-client and shell surfaces own their parents (complete)

Achieved:

- **Proxies release through their destructors.** Releasing a client
  `WaylandProxy` sends its interface's destructor request when the interface
  has exactly one without arguments and the bound version has it; otherwise
  it destroys only the local proxy. A proxy made by a request retains its
  creator and the request's object arguments, so a viewport's destroy always
  precedes its surface's. The generator emits both, for every protocol.
- **Surfaces retain what they're built on.** A `VulkanSurface` retains the
  object it was created over: the Wayland surface proxy, or on Android an
  acquired `ANativeWindow`. `addSurface` returns a
  `NucleusWindowClientRenderOutput` that retains the engine and removes its
  swapchain in its deinit; scene controllers and the shell's surface
  registry hold it. Window, popup, subsurface, layer, and lock surface
  owners destroy only their role objects, and the `wl_surface` goes with
  its last owner.
- **Ordered teardown is deleted.** `NucleusLinuxHost.shutdown()` is gone;
  `LinuxSceneController` takes the renderer and a close callback instead of
  an `unowned` host. The shell's twenty-five teardown steps reduce to ending
  its scene, the lifecycle event its views observe. No protocol action has to
  come first: the compositor destroys a closed connection's objects, and a
  held session lock stays held. The portal adapter's and UPower's `stop()`
  and the authenticator's `cancelPendingAttempt()` are deleted; D-Bus
  subscriptions and calls already release in their deinits, and the
  authenticator kills and reaps a running helper in its own. The shell
  process logs an error if its host outlives its run.

Gate evidence:

- `gpuDRM_windowClientSurfacesReleaseInAnyOrder` runs a client process
  against the fixture compositor on the RTX 4070 Ti. It builds a window, a
  popup, a subsurface, a layer surface, and a session lock with its lock
  surface, a swapchain over each surface with validation, then releases them
  and the host in four orders: the host first and last, each surface before
  and after its swapchain, and a parent before its children. Every order
  exits cleanly, with no validation error and no protocol error. With
  proxies not retaining their parents, all four fail.
- `releasingAProxySendsItsDestructorAfterItsChildren` reads the requests from
  the wire; with the old release, four expectations fail.
  `releasingTheAuthenticatorKillsAndReapsItsHelper` fails without the kill.
- The Linux host presentation tests exit through the host's own loop.
- Every window-client, shell, Wayland client, and Linux host lane passes,
  with `gpu-drm`, and the Android host builds.
- Not covered by a lane: neither validation nor the compositor can see a
  `wl_surface` destroyed under a live `VkSurfaceKHR` before a frame presents
  through it, so the swapchain's retention of its surface has no failing
  test. The shell host's release is checked by its log line in a seat run.

## Phase 4 — Give the compositor's Wayland runtime dependencies, not a root (complete)

Achieved:

- **One model, one root.** `RouterModel` holds the server, window manager,
  diagnostics, window transactions, cursor surface, and session-lock gate,
  and retains nothing built on it. `RouterHost` is the composition root: it
  owns the model, the router graph, and the input and Xwayland hosts it
  attaches, and nothing references it back. `WaylandRuntime` builds the
  graph at initialization from the scene author, so `activateRouter` and the
  optional graph are gone; `Desktop` creates its scene author first.
- **Drivers and protocol objects.** Every driver and protocol object retains
  what it uses: the model, the compositor, the seat, the feeder, the hit
  tester, or its manager. A reference against that direction, such as a
  manager's input dispatch or Xwayland host, is `weak` and absence is
  shutdown. Input dispatch, `InputHost`, the Xwayland window manager, and the
  Xwayland host retain the graph. The runtime has no `unowned` reference.
- **Session lock.** `SessionLockGate` is pure security state;
  `RouterSessionLockDriver` sequences lock and unlock across the feeder, the
  gate, and the seat. `RouterHitTester` replaces the free hit-test function.
- **Xwayland and listeners.** `XwaylandXWM` disconnects xcb,
  `XwaylandProcess` destroys its client and terminates the X server,
  `XwaylandDisplay` closes and unlinks its sockets, and
  `SecurityContextListener` closes its descriptors, each in its deinit. The
  Xwayland host releases them window manager first. The Xwayland client's
  identity, which the global filter reads, comes from the running process.
- **Scene snapshots.** `RenderSnapshot` is a lifetime type: capturing returns
  one that retains the renderer holding the capture and releases it in its
  deinit. `SceneFeeder.shutdown()` and the runtime's `prepareShutdown()` are
  gone; the router's own deinit destroys clients before its globals.

Gate evidence:

- `WaylandRuntimeReleaseTests` release the runtime mid-drag, mid-selection
  transfer (an owner and a data-control reader holding the pipe), mid-lock
  with a lock surface, with a security context listening, and with real
  Xwayland running with a connected X client and its window manager up. Each
  checks that the graph and model are freed and every client disconnected;
  the listener's socket refuses connections and its close pipe lost its
  reader; the X server is reaped and its lock and socket files removed.
  Removing the router's client destruction fails four of them; removing the
  X server's termination fails the Xwayland one.
- They pass under `sanitize.address.compositor-wayland-release` and
  `sanitize.undefined.compositor-wayland-release`, whose lanes declare the
  role's new `xwayland` package. `sanitize.address.compositor-wayland-lifetime`
  passes.
- Every `NucleusCompositor*` and `NucleusRenderServerRuntimeTests` lane, the
  window-client pasteboard and input integration lanes, the shell product
  lane, and `gpu-drm` on an RTX 4070 Ti pass.

## Phase 5 — Reduce the composition roots to protocol actions (complete)

Achieved:

- **Strong dependencies.** `DRMOutputBackend`, `VirtualOutputBackend`,
  `OutputTopology`, `DisplayFrameDemand`, the binding resolver, and the cursor
  theme service hold their constructor dependencies strongly; the 14
  `unowned` references are gone. The readiness callback captures the runtime
  weakly.
- **One time source.** `DesktopTimeSource`, which the output backend owns,
  replaces the layout's clock closure and each display's `unowned` reach back
  into the layout: the layout and every display retain it, and a virtual
  backend steps it.
- **The render service.** The server owns it and it holds no reference back;
  the backends' `shutdown()` methods are deleted.
- **The seat closes the DRM device.** `SeatDeviceOperations` retains the
  libseat session, so the primary node closes through the seat after its last
  user, whenever the input host goes.
- **Teardown is protocol actions.** `CompositorBringup.teardown()` stops
  accepting clients and revokes the shell's session, disconnects every
  client, ends Xwayland, and cancels pending presentation callbacks, after
  the loop disabled the outputs. `shutdownInput()` and the fixture's ordered
  deinit are deleted, and input attaches once.
- **Rules.** The durable rules moved into the
  [runtime architecture](nucleus-runtime-architecture.md#resource-lifetime).

Gate evidence:

- `RuntimeReleaseTests` releases a compositor runtime after its device
  discovery failed and before bring-up: the runtime and its server end, and
  the control channel's peer reads end of stream. With the readiness callback
  capturing the runtime strongly, the test fails.
- `gpuDRM_releasingTheDesktopMidFrameReleasesItsGraph` composes a client's
  frame on the RTX 4070 Ti and releases the desktop with its flip pending;
  the server and backend end while the client lives on. It runs in its own
  process for NVIDIA's
  [eleven-instance fault](linux-build-toolchain-faults.md#nvidia-stops-listing-its-gpu-after-eleven-instances).
- The address and undefined-behavior `compositor-wayland-release` lanes and
  `compositor-wayland-lifetime` pass, with every `NucleusCompositor*`,
  render-server runtime, renderer, shell product, and Linux host lane,
  `gpu-drm`, and `gpu-headless`.
- Not covered by a lane: neither backend can lose its device, so release
  after device loss, and a session starting and ending from a seat with the
  shell logging no host outliving its run, remain for a seat run.
