# NitroUI SDK plan

Status: active. Phases 1 through 3 deliver the core native SDK after
[platform Phase 4](nitro-ui-platform-plan.md#phase-4--qualify-an-interactive-native-application).
Phases 4 through 8 add native libraries in order after
[platform Phase 7](nitro-ui-platform-plan.md#phase-7--run-applications-without-a-native-build),
each qualified by an application that has no native code. Phase 9 verifies
the expanded SDK after platform Phase 10. [Optional Web delivery](#optional-web-delivery)
is deferred until platform Phase 7 and [Web Phase 6](../../platforms/web/bitmeadow-web-platform-plan.md#phase-6--deliver-the-web-sdk)
pass. It proceeds independently of native Phases 4 through 9.

## Invariant

A third-party NitroUI application builds on macOS and Linux from one SwiftPM
package that depends on the published `bitmeadow-sdk` and one `package.json`
that depends on the published `@bitmeadow` npm packages, with nothing else
from Bitmeadow. `swift build` produces an executable whose windows run the
application's TypeScript. The same TypeScript runs on NitroUI's iOS and
Android platforms from the application's `ios/` and `android/` projects; the
Swift package is its `bitmeadow/` project.

An application with no native code of its own has no Swift package. The
SDK's [application host](nitro-ui-platform-plan.md#phase-7--run-applications-without-a-native-build)
runs it from its `package.json`, TypeScript and assets, with the graphics,
audio and storage libraries of Phases 4 through 8. It draws, renders 3D
scenes, writes shaders, plays sound and stores data in TypeScript alone, and
every edit applies through Fast Refresh.

- `BitmeadowNitroUI` is a public product of the published SDK on both
  platforms, beside `NitroModules`. Its public surface is an application type
  that launches a NitroUI application, a BitmeadowUI view that hosts a NitroUI
  root inside a scene composed in Swift, the bundle source either loads, and
  the registration of the Nitro classes an application links.
- Hermes and Nitro ship as binary targets using the
  [native SDK distribution contract](../../distribution/swift-sdk-distribution.md).
  Add the Worklets package with platform Phase 9. The SDK carries
  `hermesc` and `shermes` built from the same Hermes source as the runtime,
  so bytecode, compiled framework, and runtime cannot disagree.
- An application extends Bitmeadow natively through Nitro. It declares modules
  and views as Nitro specs implemented in its own Swift or C++, and installs
  libraries whose specs carry `@Bitmeadow` implementations, in development and
  shipped builds alike.
- Publish the supported `@bitmeadow` npm packages, including forks,
  from the SDK revision at its version. Record each upstream version and
  revision separately. One manifest identifies the compatible native
  artifacts, JavaScript packages, generators and compiler inputs.
  Check the exact dependencies selected by the application. Reject
  missing, mismatched or unsupported inputs before running its code.

## Decisions

- **The JavaScript packages publish to npm.** NitroUI resolves modules from
  `node_modules`, and an application already installs `react` and NitroUI
  from npm. An application aliases each upstream name
  to its fork (`nitro-ui-renderer`, `nitro-core`, `react-native-worklets`,
  and the rest), so libraries that import upstream names resolve the forks.
  The aliases go away for each package whose Bitmeadow platform upstream
  adopts.
- **Bundling is a SwiftPM build-tool plugin.** `swift build` remains the only
  build command on both platforms. The plugin runs `nitro-ui bundle
  --platform bitmeadow` with the SDK's compilers; SwiftPM gives build-tool
  plugins no network, so the application's JavaScript dependencies are
  installed before the build, and the plugin fails clearly when they are
  absent. Bundling runs on Bun, as NitroUI's CLI does; Bun is a consumer
  prerequisite beside Swift.
- **An application without native code bundles outside SwiftPM.** The
  fork's CLI serves it while it is edited and writes its bundle directory
  once it is installed, and the application host loads either. It needs
  Bun and no Swift toolchain.
- **Host-specific output.** Use NitroUI's bundler for the same TypeScript
  and pinned dependencies. Installed releases use the SDK's `hermesc` for
  the application and `shermes` for the framework. [Web builds](#optional-web-delivery)
  emit browser JavaScript and generated bindings to Swift/Wasm.
- **Versions match exactly.** Pin each required peer, including React,
  to the version exercised with the native build. Adding a library must
  leave applications that omit it free of its tools and runtime.
- **Test the consumer path.** Bundle independent synthetic fixtures with
  the same tools and registration path as applications. Keep external
  samples and their checks in their own repository.
- **Implementations live in local packages.** An application's own modules
  and views live in a SwiftPM package inside its `bitmeadow/` project, whose
  targets Nitrogen generates with the C++ interoperability Nitro's Swift
  bridge needs. The application target depends on that package and never
  enables C++ interoperability itself.
- **Generated code is checked in and verified.** Nitrogen's output is
  committed beside the specs, as Nitro libraries ship it, so the editor,
  `tsc`, the bundler, and SwiftPM read it without a generation step. The
  plugin regenerates it in its work directory and fails the build, naming
  the file, when the checked-in output differs from its spec.
- **Registration follows the target graph.** The plugin collects linked
  registration tables. The embedding host selects the entries allowed
  in each runtime before loading a bundle. Test a linked class excluded
  from one runtime. JavaScript cannot add native implementations.
- **Libraries reach Bitmeadow through Nitro.** A library supports Bitmeadow by
  declaring `@Bitmeadow` implementations in its specs and, where its
  JavaScript differs, a `nitro-ui` export. Its npm package carries the
  SwiftPM package Nitrogen generates, and the application depends on it by
  path, `.package(path: "../node_modules/<library>")`. Libraries without a
  Bitmeadow implementation do not run on Bitmeadow.

## Phase 1 — Export the NitroUI platform

Start with the packages used by the [native application](nitro-ui-native-qualification.md).
Include the core renderer, controls, input and a consumer-defined Swift
module. Keep networking, developer services and Worklets out of this
dependency graph. Apply the [public API review](../../architecture/system-architecture-qualification.md#baseline-review)
to each addition.

Expose the [native integration](nitro-ui-native-integration-plan.md)
contract for custom Swift views and embedded React roots. Document
typed props, commands, event cancellation, slots, intrinsic measurement,
focus, accessibility, error reporting and asynchronous unmount completion.
Keep raw layout identities and unchecked entry points private. Document
capability discovery and unsupported operations. Include matching layout
bindings and generator inputs in the [compatibility set](nitro-ui-upstream-compatibility-plan.md).

`BitmeadowNitroUI` and `NitroModules` join the SDK's products and the supported
public products in `AGENTS.md`. The export carries Hermes and Nitro
as binary targets, their public headers in the header tree, and
`hermesc` and `shermes` as executable artifact bundles for macOS arm64 and
Linux x86_64. Every public declaration carries a doc comment, and the
application type's shows a NitroUI application launched from `@main`. The
[Linux SDK](../../distribution/swift-sdk-distribution.md#linux-sdk) names
what a NitroUI application needs of its host at run time beyond a native
one: [ICU 74 or newer](../../architecture/bitmeadow-runtime-architecture.md#linux-abi-contract).

Gate: on macOS and Linux x86_64, the consumer fixture depends on the exported
SDK alone, launches a NitroUI application from a bytecode resource, and hosts
a second NitroUI root inside a BitmeadowUI scene composed in Swift.
Verify both roots use the [BitmeadowUI layout solver](../ui/bitmeadow-ui-api-contract.md#layout-model).
Check the [linked modules](../ui/native-layout-qualification.md#module-and-consumer-checks)
for one solver and no standalone layout dependency.
Exclude the reference provider from the Bitmeadow link and SDK payload.

## Phase 2 — Bundle in the consumer's build

`NitroUIBundlePlugin` bundles the application in every build. Debug builds
embed bytecode. Platform Phase 6 adds loading from a development server.
Release builds use the [platform recipe](nitro-ui-platform-plan.md#release-execution)
to compile framework C and embed application bytecode. The plugin runs
Nitrogen over every spec in the target's dependency graph, fails on stale
output, collects the registration tables, and checks the version manifest.
With platform Phase 7 it also compiles the framework alone, for a target
that hosts applications chosen at run time and bundles none of its own.

**Gate.** On macOS and Linux x86_64, the consumer fixture's debug and
release builds launch with only `swift build` after the JavaScript install.
Editing a spec without regenerating fails `swift build` naming the stale
file. A mismatched `nitro-ui-renderer` fails the build naming both versions.
When assembling [macOS bundles](../../platforms/macos/macos-metal-app-host-plan.md#phase-8--assemble-application-bundles),
check the NitroUI resources and signature alongside a Swift-only
control. Verify that the control still builds without the plugin,
JavaScript tools or Hermes.

## Phase 3 — Publish the platform with the SDK

Verify the staged Swift and npm packages together with the consumer
fixture. Include the Nitro and NitroUI forks and input bindings. Document
the supported set, unsupported imports and the exact build inputs in the
SDK and its skill. Test a mismatched compiler, stale binding and wrong
bundle before exercising the matching artifacts.

**Gate.** On clean macOS and Linux x86_64 hosts build the editable list
in `bitmeadowhq/samples` from published packages alone. Implement its store
as an application Nitro module. Repeat [native qualification](nitro-ui-native-qualification.md)
in release mode, including teardown with a pending save. Record versions
and results separately for staged and published packages. Keep the
external sample independent of platform CI and publication.

## Phase 4 — WebGPU

This phase serves JavaScript applications embedded in native Bitmeadow.
The Web host uses browser WebGPU. Keep native Dawn outside the Web
dependency graph. Qualify device ownership and loss on each host.

Applications run GPU compute and custom rendering through WebGPU, so TypeGPU
and three.js's `WebGPURenderer` run on Bitmeadow. WGSL is the shading
language of applications: the application or its library writes it in
TypeScript, and Dawn validates it and translates it for the host's GPU when
the application creates the shader. Nothing compiles ahead of time, so a
shader edit applies through Fast Refresh, and no application hands the
driver a shader Dawn has not validated.

- **Bindings.** `react-native-wgpu`'s C++ WebGPU bindings, plain JSI over
  Dawn, install into a runtime through `bitmeadowhq/react-native-wgpu`, which
  adds a `nitro-ui` export whose canvas is a NitroUI view, implemented for
  Bitmeadow.
- **One Dawn device per application.** Collider builds Dawn at a pinned
  commit for macOS arm64 on Metal and Linux x86_64 on Vulkan, and the SDK
  exports it. The canvas renders into a texture the platform shares with
  BitmeadowUI's renderer, an IOSurface on macOS and a DMA-BUF on Linux, and
  BitmeadowUI composites it as an external image in the view's frame,
  synchronized with the frame it belongs to.
- **First frame.** A canvas prepares off the main actor, so today a
  window's first presented frame can lack it, and `bitmeadow run --check`
  accepts and captures that frame. The scene publishes, with its content,
  whether an external image is still preparing, and the launch check and an
  offscreen render of a window take the first frame published after every
  one has drawn or failed.

WebGPU complements the native [GPU and Slang toolkit](../../graphics/bitmeadow-gpu-plan.md),
which serves applications that own a render pass in Swift.

Gate: on macOS and Linux x86_64, an application with no native code, run in
the application host, runs a TypeGPU compute shader whose result it renders
and a three.js scene on `WebGPURenderer`; a canvas updates in the same
presented frame as the views around it; the launch check's capture shows
the canvas drawn; a Fast Refresh edit to a shader
applies while the component keeps its state; a shader that fails validation
throws an error naming its line and leaves the application running; the
application recovers its canvas after its device is lost.

## Phase 5 — Draw in two dimensions with Skia

Applications draw paths, text, images, gradients, filters and shader effects
through `@shopify/react-native-skia`'s API, so components and code written
for it run on Bitmeadow with their drawing code unchanged.

- **Bindings.** The package's C++ bindings, plain JSI over Skia, install into
  a runtime through `bitmeadowhq/react-native-skia`, which adds a `nitro-ui`
  export whose canvas is a NitroUI view, implemented for Bitmeadow.
- **One Skia.** The bindings compile against the Skia the SDK carries for
  BitmeadowUI's renderer. An application links no second copy.
- **In the view's frame.** A canvas records a picture, and BitmeadowUI draws
  it in order with the views around it, in the frame its change belongs to.
  It needs no texture or device of its own, it is in the first presented
  frame, and an offscreen render of the window includes it.
- **Shader effects.** SkSL runtime effects compile through Skia when the
  application creates them. They take uniforms and child shaders, images
  among them, and a program that fails to compile throws a JavaScript
  `Error`.
- **Images and text.** Encoded images decode through BitmeadowUI's image
  pipeline with `ImageView`'s formats and color handling. Text uses
  BitmeadowUI's fonts and shaping.
- **Animation.** A canvas redraws from the main runtime's animation frames.
  Values driven from a Worklets runtime join with
  [platform Phase 9](nitro-ui-platform-plan.md#phase-9--run-javascript-off-the-main-actor-with-worklets).

Gate: on macOS and Linux x86_64, an application with no native code, run in
the application host, draws paths, shaped text, an image under a blur and a
runtime effect that samples the image, with a uniform it changes every
animation frame; the canvas is in the first presented frame and in an
offscreen render of the window, between the views below and above it; both
hosts match reference images within the renderer's tolerance; an effect that
fails to compile throws an `Error` naming its line; a Fast Refresh edit to
the effect's source applies while the component keeps its state.

## Phase 6 — three.js and React Three Fiber applications

A three.js or React Three Fiber application written for the web runs on
Bitmeadow with its scene code unchanged, on Phase 4's `WebGPURenderer`.

- **`@bitmeadow/three`** mounts a React Three Fiber root through its core
  `createRoot` on a WebGPU canvas, presents each rendered frame, and drives
  React Three Fiber's pointer events from the canvas's pointer and gesture
  events, so `onClick`, `onPointerOver`, and raycasting work with a mouse, a
  trackpad, and touch. Orbit and pan controls are provided over NitroUI
  gestures, since drei's DOM controls cannot attach.
- **Assets.** Imported assets resolve through NitroUI's asset imports and
  load with `fetch`, from the dev server in development and from the
  application's bundle directory once installed.
- **Textures decode natively.** `createImageBitmap` on encoded bytes, which
  three.js's texture and glTF loaders call, decodes through BitmeadowUI's image
  pipeline with the same formats and color handling as `ImageView`.
- **Compressed assets decode natively.** Draco geometry, KTX2 textures with
  Basis Universal transcoding, and meshopt-compressed buffers decode in C++
  Nitro modules off the main actor, installed as the decoders of three.js's
  `DRACOLoader`, `KTX2Loader`, and `MeshoptDecoder`, so a glTF that uses them
  loads through `GLTFLoader` unchanged.

Gate: on macOS and Linux x86_64, an application with no native code, run in
the application host, loads a Draco-, KTX2-, and meshopt-compressed glTF
with PBR textures, an HDR environment, and a skinned animation, renders it
through React Three Fiber, answers `onClick` and hover on its meshes and
orbit, pan, and zoom from a trackpad, a mouse, and touch, and reloads its
scene code through Fast Refresh.

## Phase 7 — Web Audio through nitro-audio-api

`nitro-audio-api`, Software Mansion's Web Audio implementation as a Nitro
package for NitroUI, is the audio of every Bitmeadow application and game: its
audio graph plays, processes, and records sound, and nothing else in Bitmeadow
or the engine mixes audio.

- **Fork.** `bitmeadowhq/react-native-audio-api` carries the package's open
  host-independent core and Nitro package, and adds `@Bitmeadow`
  implementations of its `AudioAPIInstaller` and `AudioSystem` specs. The
  installer reuses the package's C++ installer unchanged.
- **Devices.** Bitmeadow implements the package's player and recorder over
  Core Audio on macOS and PipeWire on Linux. Output follows the system's
  default device across changes and hot-plug, input opens the selected
  microphone, and the device list reports both. On macOS the first recording
  asks permission through the system's prompt; Linux grants microphones to
  the session's user outside a sandbox portal. Session and audio-focus calls,
  iOS and Android concepts, complete with no effect. Media notifications
  present through Now Playing on macOS and MPRIS on Linux.
- **Runtimes.** The platform host keeps one audio host for each runtime the
  package installs into. Installing it into a Worklets runtime lands with
  [platform Phase 9](nitro-ui-platform-plan.md#phase-9--run-javascript-off-the-main-actor-with-worklets).
- **three.js.** three.js's `AudioListener`, `Audio`, and `PositionalAudio`
  play through this `AudioContext`, handed to three.js through
  `AudioContext.setContext`.
- **Build.** Collider builds the package's C++ core with Opus, Ogg, and Vorbis
  from source, and the SDK exports them. FFmpeg stays disabled, because the
  [application dependency policy](../../distribution/source-and-product-licensing.md)
  admits no copyleft code into what applications link: WAV, FLAC, MP3, Opus,
  and Vorbis decode, and other formats fail with an error naming the format.
- **Threads.** The graph renders on the device's real-time callback thread,
  so a busy main actor never interrupts playback.

Gate: on macOS and Linux x86_64, an application with no native code, run in
the application host, plays an Opus file and an oscillator through a biquad
filter and a convolver, and keeps playing while its main actor is blocked
and when the default output device changes; a positional sound attached to
a mesh of the Phase 6 scene follows the mesh; the same graph rendered
through `OfflineAudioContext` matches reference samples; on Linux a PipeWire
virtual source records into a buffer that plays back, and on macOS the user
qualifies recording from the built-in microphone; an MP4 audio file fails
with an error naming its format.

## Phase 8 — Store data with nitro-mmkv

NitroUI's `nitro-mmkv` runs on Bitmeadow, so applications and games store data
with it. Bitmeadow prescribes no save format or location beyond the package's
directory.

- **Platform.** The NitroUI fork adds `@Bitmeadow` to `nitro-mmkv`'s spec,
  naming the same C++ `HybridMMKV` that iOS and Android use, and builds
  MMKV's C++ core from source for macOS and Linux.
- **Directory.** The host initializes MMKV before the bundle runs with `mmkv`
  under the application's support directory for its identifier:
  `~/Library/Application Support` on macOS and `$XDG_DATA_HOME` on Linux.
  Each store lives there under its ID. In the application host the
  identifier is the hosted application's, so two applications never read
  each other's stores.

Gate: on macOS and Linux x86_64, the consumer fixture and an application
with no native code, run in the application host, each store and read
strings, numbers, booleans, and `ArrayBuffer`s in the default store and in a
store with its own ID, list, remove, and clear keys, and read their values
back after the application restarts; a second hosted application finds none
of the first's keys.

## Phase 9 — The external sample

Extend the same SDK as platform Phases 5 through 10 qualify networking,
development tools, the application host, menus, windows, navigation and
Worklets. Add each supported package to the manifest and repeat the affected
consumer checks. Verify the core consumer still builds independently.
Teach custom views and library distribution in the SDK skill.

After platform Phase 10, expand the example in `bitmeadowhq/samples` with
`ios/`, `android/`, and `bitmeadow/` projects. Its `bitmeadow/` local package
declares a Nitro module and a Nitro view in its own Swift, and it installs a
packed library that ships a Swift and a C++ hybrid object for Bitmeadow.

Mount a Swift-authored view inside React and a React root inside a
Swift-owned scene. Resize, close and recreate them independently. Verify
deterministic resource release even while wrappers remain reachable.
Run native integration Phase 5 and compatibility Phase 4 on the staged
and published packages.

Gate: the sample's tests call a synchronous method, await a promise, pass a
callback, observe a thrown Swift error as a JavaScript `Error`, observe a
hybrid object released after its JavaScript wrapper is collected, update a
view prop, receive a view event, and observe the view sized by its content;
the application's `tsc` passes over the generated declarations; the samples
check passes on macOS and Linux x86_64 after the next publication.

## Optional Web delivery

Let an application select NitroUI for a Web build through its SDK
dependencies. Keep the ordinary Swift Web product usable on its own.
The [application without native code](nitro-ui-platform-plan.md#phase-7--run-applications-without-a-native-build)
establishes the portable application contract. Web Phase 6 supplies the
loader, browser host and versioned SDK inputs.

1. Bundle the framework and application as JavaScript for the browser
   engine. Generate the Web adapters from the same Nitro specs and layout
   declarations as the native build. Key generation on those inputs and
   the generator revision. Check the SDK, package versions, generated
   bindings, Wasm exports and JS assets together before startup. Verify
   the Web build and download have no dependency on the Hermes runtime,
   its compilers, JSI or application bytecode.
2. Qualify the [Web host](nitro-ui-platform-plan.md#web-host) with the
   [same editable list](nitro-ui-native-qualification.md#one-application).
   Mount a React root beside a Swift control on the same isolated,
   threaded Web SDK. Stall the UI and verify that a published animation
   advances on the render worker. Stall the worker and check input delivery.
   Replay the same TypeScript on installed Hermes and the browser engine.
   Change Unicode labels, reorder rows and edit text during composition.
   Compare layout, event order, focus, accessibility and synchronous
   reads from callbacks. Check portable built-ins, locale and time-zone
   changes. Grow Wasm memory, detach and remount, reject stale callbacks
   and verify cleanup independently of garbage collection. Exercise
   suspension, reload, device loss and debugger pause and resume. Verify
   a release error maps back to its TypeScript source.
3. Build a clean external consumer with `bitmeadow build --platform web`
   from versioned SDK inputs. Test mismatched assets, a missing binding
   and rollback. Document supported APIs, browser requirements and
   diagnostics. Compare the Swift-only consumer's build graph, linked
   symbols and fetched assets to confirm it acquires no NitroUI inputs.

Record compressed bytes, cold and warm first interaction, peak and
retained memory, collection pauses and release after repeated mounts.
Measure input through commit and submission under load, including
synchronous stalls. Separate JS execution, binding calls, bytes copied,
string readback, layout and drawing. Use the
[browser presentation rules](../../graphics/rendering-architecture.md#browser-execution)
for frame evidence. Require the integrated consumer to pass before
advertising NitroUI support on the Web.
