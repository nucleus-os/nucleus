# Nucleus Agent Guide

Nucleus is a monorepo built with Swift 6.4 through SwiftPM.

## Default Engineering Posture

- Prefer the ideal long-term architecture over compatibility shims, dual preserved pipelines, feature-flagged old paths, or deprecated wrappers.
- Delete replaced APIs directly and fix all callers in the same change. If dead code falls out, remove it.
- Hard-require modern Vulkan/kernel/toolchain features when they fit. For Vulkan, append required extensions where the renderer declares its instance/device requirements; failing device creation is correct when requirements are missing.
- Match macOS patterns for compositor work and iOS patterns for RN library work, then account for Linux/Wayland/io_uring/Vulkan constraints.
- Do not add protocol or schema version identifiers to internal contracts whose producers and consumers always ship from the same monorepo build and cannot realistically drift. For persisted state, prefer a one-time hard migration to the new shape or a deliberate reset over preserving readers for old formats. Add a version only when a documented boundary genuinely requires one implementation to accept multiple concurrently possible formats, such as independently deployed endpoints; persistence by itself is not such a boundary.
- Do not add magic bytes by default. Magic is justified only when a parser must resynchronize after entering an unframed byte stream at an arbitrary offset, distinguish multiple formats that genuinely share one transport or storage location, or reject the wrong file type before parsing untrusted input. A dedicated socket or file path, authenticated peer, framed transport such as `SOCK_SEQPACKET`, operation discriminator, exact packet/structure size, or same-build producer and consumer is not a reason to add magic. State the concrete ambiguity or resynchronization requirement beside any new magic value.
- Swift visibility follows the supported consumer boundary. `public` is for declarations consumed outside the root Nucleus package, `package` is the default for first-party cross-module API, and implementation details remain `internal` or narrower. The manifest dependency graph restricts which targets may use package API. `public import` is import access control, not re-export syntax; deliberate facades use `@_exported import`. First-party SPI requires a concrete external-package consumer and never exists for tests, harnesses, or same-package production code.
- The supported external Swift source products are `Nucleus`, `NucleusDesktop`, `NucleusEngine`, `NucleusReactRuntime`, `NucleusFoundation`, and `NucleusSessionProtocol`. A dynamic library is a deployment boundary, not automatically a public source contract.
- Do not provide wall-clock estimates. Scope work by files, structural moves, dependencies, and risk surface.

## Workflow Directives

- The user may edit concurrently. Never revert changes without explicit permission, even if they break builds.
- When asked to commit or push, do it on the current branch (including `main`). Create a new branch only when the user explicitly asks for one; do not branch off `main` by default.
- When the current branch has unpublished local commits and its upstream has advanced, rebase the local commits onto upstream by default to preserve linear history. Create a merge commit only when the user explicitly requests one or when integrating already-published history that must not be rewritten.
- Run build and test verification through the installed `collider` command. Its workspace launcher derives the host environment and refreshes the release Collider executable whenever the current Git/toolchain source fingerprint changes. Do not source `tools/host-env.sh` manually or invoke `collider/.build/.../collider` directly. On a host with a machine build store, a command that executes a task graph re-runs itself as `nucleus-builder` through the root launcher and says so on standard error; inspection and dry runs stay in the invoking account. Do not invoke `nucleus-builder-run` by hand, and do not add an operation to its grammar to reach one: Collider decides what must cross.
- Protected `main` CI is the verification sweep, and it runs the full build and
  test graph on the newest pushed revision containing a non-documentation
  change. A newer admitted push cancels the run in flight for an older one,
  because the machine has a single execution admission and a superseded run
  holds it against the run that replaced it. A push changing only Markdown or
  repository documentation text bypasses the M2 workflow and runs the separate
  GitHub-hosted documentation-layout check, so it neither cancels nor queues
  behind an active build. Pushing another non-documentation change discards the
  previous revision's pending result: read the result for the revision you
  actually left at the tip, and re-verify a skipped one with a manual dispatch
  naming it. Local verification exists to shorten the
  feedback loop on uncommitted work, not to reproduce that sweep, so scope it to
  what changed, then push and read the CI result rather than running a component
  gate CI runs anyway. A local run also takes the single host execution
  admission, so a redundant one delays the CI run it duplicates. State plainly
  which tests the local run covered and what is left to CI.
- Which local runner depends on what the test needs, not on preference. A test
  of Collider's own host Swift code needs neither the task graph nor the build
  store, so iterate on it with `swift test --package-path collider --filter
  <pattern>`; going through Collider there rebuilds the release executable and
  crosses to the builder identity to exercise code that requires neither.
  Collider's host Swift code is two packages, and `--package-path collider`
  runs the tests of one: SwiftPM does not run a dependency package's tests, so
  `collider/engine/Tests` is reached only by `swift test --package-path
  collider/engine`. Run both before claiming the host tests pass, and say which
  of them a reported count covers -- a green count from one package while the
  other does not compile is what protected main reports as a build failure. This
  is the one place a Swift package's own tests run outside Collider, and it is
  not an exception to running builds through the `collider` command: it runs the
  package's tests, never the built Collider executable, and it produces nothing
  the build store retains. Every other test needs the graph -- Linux lanes
  executing in containers, `gpu-headless`, `gpu-drm`, `loader`, `android`,
  `cef`, release gates, and anything consuming a Swift SDK, native SDK, or
  image the graph produces -- and runs as `collider test <selection> --filter
  <pattern>`.
- A filtered test run is a distinct task from the unfiltered one, so it never
  records the full gate as satisfied, and a test product no name matches warns
  rather than failing, so one filter may cross several products.
- Format touched Swift files with the pinned toolchain's `swift-format`; the root `.swift-format` is the repository-wide formatting contract. Do not combine an unrelated repository-wide reformat with functional work.
- Do not write tests that inspect source-code shape or declaration presence/absence, such as `@hasDecl` assertions for APIs that should not exist. Test behavior and runtime contracts instead.
- Avoid full cache wipes (`rm -rf .build`) except as a last resort after source/build causes are ruled out, or if disk space is full.
- Do not launch the compositor/app, start manual interactive sessions, or run long-lived foreground processes without explicit user request.
- Remote CI/CD supports only exact revisions on protected `main`. Branch
  pushes, pull requests, forks, and pull-request-associated dispatches do not
  schedule Nucleus compute; any unsupported remote context that reaches a
  shared entrypoint fails before checkout or repository-controlled execution.
  Automated `main` builds and clean, branch, dirty, debug, and release builds
  initiated on the Mac run on the personal M2 Ultra through the dedicated
  non-admin `nucleus-builder` account and reuse that account's one persistent
  Collider cache, Apple-container application root, images, SDKs, compiler
  caches, and workspaces. Local execution receives read-only access only to the
  authoritative Nucleus checkout; the interactive `maddy` account runs no
  Actions service and shares no home, credentials, checkout write access,
  signing, or publication state with the builder. Locally dirty or non-`main`
  artifacts never qualify for delivery. Routine builds never wipe valid
  incremental state or force a clean rebuild. The same physical host remains a
  declared residual boundary against kernel, firmware, hypervisor, and
  privileged-service escapes.
- A goal may be marked complete when implementation and every agent-runnable verification gate are complete and the only remaining step is the user's own validation or interactive run. State that handoff explicitly; user-owned validation does not keep the goal open.
- React 19 and React Compiler are enabled. Do not use `useMemo`, `useCallback`, etc.
- Do not patch the vendored React Native tree. Public RN compatibility is required; Bun patches against dependencies (`patchedDependencies` in `react-native/package.json`, created with `bun patch`) are allowed.
- When writing plans, use strict sequential phase order. Do not describe phases as parallel.
- Plans must avoid git/PR/commit/branch/release mechanics. Use technical ordering language like "lands with", "happens alongside", and "as part of phase N".
- Plan voice is direct and unambiguous. Write the ideal solution without hedging between options.
- Root `docs/` is the only location for repository-owned architecture, contract,
  plan, research, qualification, and transcript documents. Do not create a
  component-level `docs/` directory, component documentation index, or standalone
  `ARCHITECTURE.md`. Package entry-point `README.md` files, `AGENTS.md`, generated
  skills and their references, and vendored documentation remain beside the
  systems that consume them.
- When writing a new document or plan, write it directly under root `docs/`. Do
  not read other documents or study formatting conventions first; use the
  structure these directives already specify (state invariant first, strict
  sequential phases, direct voice) and a globally unique `kebab-case.md`
  filename.
- `docs/README.md` is the sole authoritative documentation and plan inventory.
  Add every new document to it and keep execution order there rather than
  duplicating it across plans. Moving or renaming a document updates every
  repository reference in the same change.
- Run `python3 tools/check-documentation-layout.py` after changing documentation.
  The check rejects nested documentation trees, misplaced architecture
  documents, duplicate or non-kebab-case document names, and broken relative
  Markdown links.
- Update a plan in the same change that starts, completes, supersedes, removes, or materially changes one of its phases. Every plan states one lifecycle status: `active`, `deferred`, `complete`, or `superseded by <document>`. A phase without an explicit status is pending in the declared sequence; set `Status: active`, `Status: complete`, or `Status: superseded by <document>` as its lifecycle changes.
- A completed phase records the achieved state and concise gate evidence. Do not maintain chronological progress journals, duplicate command transcripts, or stale checklists.
- Remove a completed or superseded plan from the active execution order immediately. Keep completed plans under the owning inventory's architecture-consolidation section until their durable invariants move into architecture or contract documentation, then delete the plan. A superseded plan identifies its replacement and leaves the active inventory.
- After an architectural change, re-audit every downstream phase against the codebase and rewrite or delete stale work before continuing. Do not execute an old phase literally merely because it remains written down.
- When debugging, inspect newest relevant logs/profiles/screenshots first, add diagnostics before speculative fixes, and do not attempt more than one speculative fix without log-based evidence.
- Containers never access external networks. Every dependency lookup, resolution, download, and source acquisition runs on the host, produces a pinned local input, and completes before container execution. Containers consume only mounted source, caches, locks, SDKs, and artifacts while compiling, testing, assembling, and packaging. If container work attempts network access, move that acquisition to a host action instead of enabling networking, adding retries, or changing package-manager behavior.
- Do not stop mid-task to check in when the work is within capability. Ask only for genuine design forks, destructive actions, or blockers requiring user input.

## Build System

- Single opinionated build: all integrations compile, no profiles or feature flags.
- The authoritative development checkout lives on macOS. Remote clients access that checkout through standard private SSH and editor integration and invoke the installed `collider` command on the Mac; a remote client never owns a second checkout that must be uploaded before the Mac can build it. Do not introduce a source-snapshot service, Collider worker daemon or endpoint, or remote execution service: the M2 builds only its own checkout, and no Linux machine acts as its runner, gateway, or build worker. `docs/linux-x86-64-development-host-plan.md` adds a separate contributor workflow outside that remote topology: an independent x86_64 Linux clone provisions, builds, tests, and runs the x86_64 graph locally, consumes signed published build inputs, and shares immutable action results with the M2 through a cache-only service that implements the REAPI cache operations and no execution. That clone never builds arm64 products and is never a trusted runner, qualification authority, or publisher. Linux containers remain offline build executors and never own developer source or credentials.
- The first-party runtime graph is one SwiftPM package rooted at `Package.swift`: `core/` owns the portable render/UI core and Android host, `react-native/` owns the RN platform and native stack, `compositor/compositor-core` and `compositor/compositor` own the Wayland/DRM library and executable, `shell/` owns the out-of-process desktop shell, and `engine/` owns the real-time 3D engine behind `NucleusEngine`. Third-party source remains in root-managed submodules. The build/test/run tool is the separate `collider` package at `collider/` (the `collider` executable and `ColliderCommands`) plus its `collider/engine/` package (`ColliderCore`/`ColliderRuntime`/…). Collider consumes the root package only through `NucleusSessionProtocol`. On the supported macOS host, run `./collider-setup.sh` once on a fresh clone to validate Xcode, build the optimized binary, and install the `collider` command on PATH. Linux host setup fails explicitly until the rootless Podman backend from Phase 7 of the Linux x86_64 development host plan exists. Setup never provisions workspace artifacts. Thereafter run `collider` from any directory inside the clone for complete-checkout doctor/bootstrap/build/test operations; every operation materializes its own prerequisite graph. The installed shim delegates to `tools/collider-launcher.sh` in that clone, which derives the host environment and asks SwiftPM to refresh the release executable whenever the Git/toolchain source fingerprint differs from the successful build. The executable rejects direct invocation, and Collider refuses to run outside a clone.
- The first-party JavaScript workspace under `react-native/` uses Bun and `bun.lock`. Its exact published `react-native` package supplies the JavaScript runtime, generated TypeScript declarations, codegen scripts, ReactCommon, and generated FBReactNativeSpec sources consumed by Collider; there is no upstream Yarn dependency graph. The matching unmodified canonical React Native gitlink supplies only `ReactCxxPlatform`, which the npm package omits. The separate Hermes checkout remains the source of the Hermes engine Nucleus compiles. Do not replace Bun or reinterpret `bun.lock` with another package manager.
- External networks belong exclusively to host-side acquisition actions. Every OCI execution runs without general or external network access: Apple Container executions use the host-only network with DNS disabled, and the planned rootless Podman backend enforces the same isolation. An action that declares the Linux x86_64 development host plan's cache capability receives only a mounted Unix-domain socket to the Collider host cache proxy, never a network route, endpoint, or credential. Host SwiftPM resolution materializes the exact `Package.resolved` closure into the mounted scratch/cache before Linux compilation, and host Bun installs the exact `bun.lock` closure for Linux multiarch before React Native container work. Containers compile, test, assemble, and package only already-materialized inputs.
- First-party C/C++ shims consumed by Swift are SwiftPM C targets plus module maps. C++ libraries (Skia Graphite, ReactCommon/Hermes/folly) are reached via C++ interop. Every Swift target sets `.interoperabilityMode(.Cxx)`; there is no non-cxx tier, so which module may import which is never a build question. Keeping C++ types out of Swift domain models remains the rule, held by review rather than by the module graph: the boundary carries opaque handles, scalars, and value structs of those. A Swift→C++ callback seam is a `std::function` typedef in the public header, which Swift satisfies with `.init { … }` over a thick closure (`MountingObserver.hpp`, `ReactRuntimeHostFacade.hpp`, `TextLayoutManager.hpp`, `TurboModuleRegistry.hpp`). Swift implements a C++ virtual interface through an abstract base in the header plus a bridge subclass holding those closures, either file-local in an anonymous namespace behind a `noexcept` factory returning `shared_ptr` (`SwiftMountingObserverBridge.cpp`) or constructed directly (`NucleusPlatformTimerRegistry`). A first-party C++ seam carries no `void *` context pointer, no paired release callback, and no `@convention(c)` trampoline; `std::function` owns its captures and destroys them. Because that destruction releases Swift captures and can run arbitrary deinitializers, a replaced or cleared callable drops outside any lock the seam holds, or teardown deadlocks by re-entering the seam. `@convention(c)` is correct only where an external C library demands a function-pointer vtable (libwayland listeners, libdrm event handlers, PAM conversation). Seams the Swift side owns end to end stay Swift protocols and are not interop at all (`RenderUploadSink` in `NucleusAppHostProtocols`). Genuine Swift→C entry points (the JNI/on-device and headless-test harnesses) use `@c` / `@c @implementation`, which type-check C-compatibility and emit the C declaration.
- Two constraints follow from every target parsing C headers in C++ mode. A first-party C header declaring a non-inline function wraps it in `extern "C"` guards, or the caller emits a mangled reference the C implementation never defines — which surfaces at link, not compile, with a demangled signature in the error. `static inline` façades (`NucleusLinuxDBusC.h`) are exempt because they emit per translation unit and need no linkage agreement. Separately, Swift cannot catch C++ exceptions: an entry point into a throwing C++ library is `noexcept` with an internal catch-all, or the process terminates.
- The native C++ stack is provisioned into per-target roots such as `~/.cache/nucleus/nucleus-native-sdk/linux-arm64`, split into `render` (owned by `core/`), `rn` (owned by `react-native/`), and `wayland` (owned by `swift-wayland/`). Linux/amd64 and Android/arm64 use sibling target roots. Skia, Wayland, Hermes, React Native C++, and their compiler caches live in component-and-target-specific Collider workspaces; only finished libraries, generated public headers, pkg-config metadata, and required host tools enter the staged native SDK. The top-level staged bootstrap owns the complete dependency order and artifact fingerprints.
- Linux Swift target-runtime and SwiftPM compilation/link intermediates live in architecture-specific Collider persistent workspaces, with compiler caches in separate architecture-specific workspaces. The host owns read-only source and dependency inputs plus bounded runtime, SDK, and SwiftPM product exports; containers never bind-mount a host Linux `.build` directory.
- Collider container storage has four disjoint classes: read-only host inputs, bounded writable host exports modeled as action outputs, named persistent workspaces for materialized case-sensitive Linux source, intermediates, and compiler caches, and tmpfs for `/tmp` and the container home. Each source, build, and compiler-cache role uses a separate workspace; materialized source is never authoritative. `OCIMount` never represents general writable scratch storage. Deleting every owned workspace must preserve all authoritative inputs and finished artifacts and leave every product reproducible.
- The Swift 6.4 source closure lives under `swift-sdk/source/`. Modified repositories point at genuine `nucleus-os` forks and unmodified repositories point at canonical upstreams. Collider validates but never selects, fetches, resets, cleans, patches, or materializes that source. macOS uses Xcode and the Apple-container Linux/arm64 builder uses the matching official Swift.org compiler as a bootstrap compiler. Before constructing the production builder, Collider resolves the exact pinned SwiftPM dependency closure on the host, compiles the pinned `nucleus-os` SwiftPM and SwiftBuild sources offline as one native arm64 `swift-package-manager` host executable in a persistent workspace, and publishes a bounded host artifact containing that executable, its `swift-package` and `swift-build` links, matching resources, and provenance. Production SwiftPM container actions mount that artifact read-only at `/swiftpm-overlay`, invoke the unified executable directly with its command mode selected explicitly, and use the official arm64 compiler through `SWIFTPM_CUSTOM_BIN_DIR`; the overlay revision participates in their toolchain and task identities. The stable production builder image removes the official adjacent SwiftPM executables, but never contains or depends on the overlay artifact. Overlay changes therefore do not rebuild or unpack the heavyweight builder image. The overlay does not replace the compiler, driver, LLVM, Clang, standard library, or target SDK, and no GitHub-hosted workflow builds or publishes it. The target-SDK graph never builds the Swift compiler, Swift driver, LLVM, Clang, SourceKit-LSP, DocC, or another host toolchain. The runtime build compiles and configures no LLVM: it takes LLVM and Clang from the builder image, and `llvm-project` is not part of the source closure. `collider build swift-sdk --rebuild` builds the Linux target standard library and overlays, Dispatch, Foundation, XCTest, and Swift Testing natively for arm64 and by cross-compilation for amd64, assembles both into one Linux Swift SDK artifact, and installs the official Android Swift SDK artifact.

### Prerequisites

A fresh clone on the supported macOS host installs the `collider` command with
`./collider-setup.sh`. Run `collider doctor` to validate the host, then
`collider build`; the build owns and materializes its complete target-SDK and
native-artifact prerequisite graph. `collider bootstrap <component>` remains an
explicit way to provision a native dependency closure without building the
Swift products.

Skia third-party dependencies are synced by Collider:

```sh
collider bootstrap core
```

## Submodules

Submodules are detached HEADs. If one needs first-party patches, use a genuine upstream fork under `nucleus-os`, repoint the submodule at the fork, and push over SSH: `git push origin HEAD:refs/heads/<branch>`.

The monorepo root is the source-control and release boundary. First-party package directories are not submodules.
