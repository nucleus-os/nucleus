# React Native SDK plan

Status: active. Phases 1 and 2 are complete. Phase 3 onward follows the rest of
that plan, Phase 8 of the
[macOS Metal app host plan](macos-metal-app-host-plan.md), Phases 1 and 2 of
the [Linux application host plan](linux-app-host-plan.md), and Phase 7 of the
[Swift SDK distribution plan](swift-sdk-distribution-plan.md). Phases 3 through 6 publish the runtime and the sample
without application native code. Phase 7, application native modules and
views, follows Phases 1 and 2 of the [Nitro plan](nitro-plan.md), whose
Nucleus platform it publishes. Phase 8, WebGPU and React Native Skia,
Phase 9, Web Audio through `react-native-audio-api`, Phase 10, three.js and
React Three Fiber applications, and Phase 11, `react-native-mmkv`, follow it
in order; the plan is complete only with all five.

## Invariant

A third-party React Native application builds on macOS and Linux from one
SwiftPM package that depends on the published `nucleus-sdk` and one
`package.json` that depends on the published `@nucleus-os` npm packages, with
nothing else from Nucleus. `swift build` produces an executable whose window
runs the application's JavaScript as Hermes bytecode; no step outside SwiftPM
and the JavaScript package manager's install is required.

- `NucleusReactRuntime` is a product of the published SDK on both platforms.
  Its public surface is a NucleusUI view that runs a React Native application
  in any scene, the bundle source that view loads, and the declarations an
  application extends React Native with.
- An application extends React Native natively. It declares native modules
  and native views as Nitro specs implemented in its own Swift or C++, and it
  installs React Native libraries whose Nitro specs carry a Nucleus
  implementation, in development and in shipped builds alike. JavaScript
  types and native interfaces are generated from the same spec, so the two
  cannot disagree. Phases 3 through 6 publish the SDK without application
  native code; Phase 7 adds it.
- The React Native native stack ships as binary targets beside Skia: an
  XCFramework on macOS, static-library artifact bundles on Linux, one GitHub
  Release per checksum.
- The SDK carries the Hermes compiler built from the same Hermes source as the
  runtime, and a build-tool plugin that bundles the application's JavaScript
  with Metro and compiles it with that compiler. Bytecode and runtime cannot
  disagree.
- The `@nucleus-os` npm packages publish from the same protected-main revision
  as the SDK, at the SDK's version. The SDK carries a manifest of the exact
  JavaScript versions its native code was built against: `@nucleus-os/app`,
  `react`, `react-native`, `react-native-reanimated`, `react-native-worklets`,
  `react-native-gesture-handler`, `react-native-audio-api`, and the fork's
  Nitro packages. The plugin fails a build whose installed version of any of
  them differs.

## Decisions

- **The JavaScript packages publish to npm.** Metro resolves modules from
  `node_modules`, and an application already installs `react`,
  `react-native`, and Reanimated from npm; shipping the Nucleus packages
  anywhere else would make the application resolve them through a second
  mechanism. The `@nucleus-os` packages and the native runtime come from one
  build, so they share one version and neither is published without the other.
- **Bundling is a SwiftPM build-tool plugin.** `swift build` remains the only
  build command, on both platforms, as the `cutaway` sample's Metal plugin
  establishes for shaders. A separate command-line tool would be a second
  build entry point that every application has to sequence by hand. SwiftPM
  gives build-tool plugins no network, so the application's JavaScript
  dependencies are installed before the build; the plugin fails clearly when
  they are absent.
- **One bundling contract.** JavaScript becomes bytecode one way: Metro with
  `@nucleus-os/app/tools/metro-config`, then the SDK's `hermesc`. The plugin
  is that contract's SwiftPM driver; `nucleus build` in the
  [engine projects plan](nucleus-engine-projects-and-editor-plan.md) drives
  the same configuration and compiler from its task graph rather than
  provisioning its own.
- **The SDK ships `hermesc`.** The npm `hermes-compiler` package's binaries
  come from a different Hermes build and do not cover every Linux
  architecture. The compiler built by the React Native recipe is exported as
  an executable artifact bundle for macOS arm64 and Linux x86_64.
- **The dependency fixes stay in the native build.** The Reanimated and
  Worklets Bun patches change only their C++ sources, which compile into the
  shipped native libraries. Applications install those packages unpatched.
- **JavaScript and native versions match exactly.** `@nucleus-os/app`
  declares `react`, `react-native`, Reanimated, and Worklets as exact peer
  dependencies, the versions the native build compiles. Ranges would admit
  combinations the SDK never built: Worklets refuses to start when its Babel
  plugin and native runtime differ, and a `react-native` mismatch breaks
  Fabric without one.
- **One command drives Metro.** `@nucleus-os/app` ships the `nucleus-react`
  executable. `nucleus-react start` serves an application from Metro with
  React Native's development middleware (`/hot`, `/message`, `/symbolicate`,
  and the debugger endpoints), so an application needs neither the React
  Native community CLI nor a configuration of its own beyond
  `metro.config.js`. `nucleus-react bundle` produces Hermes bytecode with
  Metro and a named `hermesc`. The build plugin, `nucleus build`, and the
  repository's own tests run these two commands and nothing else.
- **Test applications are applications.** A test that runs JavaScript runs a
  React Native application under `react-native/test-apps`, bundled or served
  by `nucleus-react` exactly as a consumer's is. No test drives Fabric's
  JavaScript bindings by hand or compiles hand-written JavaScript.
- **Bundling runs on Node.** Metro supports Node, and every React Native
  developer has it. Node is a consumer prerequisite alongside Swift and the
  package manager; the monorepo's own tooling stays on Bun.
- **Native extensions are Nitro specs.** Nitro, built from the fork the
  [Nitro plan](nitro-plan.md) owns, is the one way native code becomes
  callable from JavaScript, so `NitroModules` is a product of the SDK and the
  fork's JavaScript packages publish beside `@nucleus-os/app`. A module or
  view is a `.nitro.ts` spec with a `@Nucleus` implementation in Swift or
  C++; a view's implementation is a NucleusUI view. An application aliases
  `nitro-core` and `react-native-nitro-modules` to the fork's packages, so
  libraries that import Nitro by its upstream names resolve the fork.
- **Implementations live in local packages.** An application's own modules
  and views live in a SwiftPM package inside the application, whose targets
  Nitrogen generates with the C++ interoperability Nitro's Swift bridge
  needs. The application target depends on that package and never enables
  C++ interoperability itself.
- **Generated code is checked in and verified.** Nitrogen's output is
  committed beside the specs, as Nitro libraries ship it, so the editor,
  `tsc`, Metro, and SwiftPM read it without a generation step.
  `ReactBundlePlugin` regenerates it in its work directory and fails the
  build, naming the file, when the checked-in output differs from its spec.
- **Registration follows the target graph.** `ReactBundlePlugin` collects the
  Nitro registrations of the application target's recursive dependencies,
  which the bundle it produces carries to `ReactView`; a development-server
  bundle takes the same registrations. An application never lists its modules
  by hand, and every module and view it links is available to its JavaScript.
- **Libraries reach Nucleus through Nitro.** A React Native library supports
  Nucleus by declaring `@Nucleus` implementations in its Nitro specs; its npm
  package carries the SwiftPM package Nitrogen generates, and the
  application depends on it by path, `.package(path: "node_modules/<library>")`,
  which resolves because installing JavaScript dependencies precedes the
  build. A library built on TurboModules or Fabric codegen supports Nucleus by
  moving to Nitro; the SDK has no second path for it. Libraries without a
  Nucleus implementation do not run on Nucleus.
- **Native code outside the runtime uses React Native's stable C++ API.**
  Every C++ target an application or library compiles against React Native,
  including Nitrogen's generated view code, defines `RN_STRICT_API`, and
  `RN_ALLOW_FRAMEWORKS` only where that code includes framework-tier
  headers. The SDK's headers
  satisfy that: no header a consumer includes reaches a private React Native
  header. React Native's own sources and the runtime host are the platform and
  define neither, as React Native's iOS and Android platforms define
  `RN_BUILDING`.

## Phase 1 — Run a React Native application in any scene

Status: complete. `ReactView` and `ReactBundle` are the public runtime surface
and `Host` is deleted. `ReactApplicationTests` passed the gate on Linux arm64
over the `counter` test application in protected-main run 47876933885 on `6f231fa7`.

The monorepo gains the public API, on both application hosts.

- `ReactView` is a NucleusUI view that owns one runtime surface: it creates
  the runtime, evaluates its `ReactBundle`, registers a surface whose root is
  the view's own `View` (the `MountSurfaceContext.rootView` the mount
  consumer already fills), sizes it from the view's layout, and runs the
  named `AppRegistry` component. Display metrics, appearance, application
  state, and the JavaScript wake handler come from the view's `UIContext`, and
  its presentation frame source from the window presenting it.
- `ReactBundle` names where the JavaScript comes from: Hermes bytecode in a
  `Foundation.Bundle` resource (what the Phase 4 plugin produces), or a Metro
  server URL for development, evaluated as source.
- `ReactView` and `ReactBundle` replace the public runtime surface. Today
  `Host` exposes surface registration, sizing, and `runApplication` publicly,
  but a surface can reach a view only through the `package`
  `MountSurfaceContext`, so no external caller can display one. `Host`,
  `FabricMountReport`, `setPresentationFrameSource`, and
  `makeReactRuntimeHost()` become `package` or are deleted, and the
  public-source contract client moves to `ReactView`. Only first-party targets
  import `NucleusReactRuntimeCxx`, so its whole API becomes `package` and it
  leaves the SDK's public surface.
- Both types carry doc comments, and `ReactView`'s shows an application
  placed in a window: the SDK's published documentation is its doc comments.
- **`nucleus-react`.** `@nucleus-os/app/tools/metro-config` configures an
  application from its own root: the project root is the application,
  `node_modules` resolves from there through Bun's and npm's layouts alike,
  and the watch folders are the real directories its dependencies resolve
  to. `nucleus-react bundle` runs Metro for platform `nucleus` and compiles
  the result with the `hermesc` it is given, writing the bytecode and its
  source map.
- **Test applications.** `react-native/test-apps/*` are members of the
  JavaScript workspace. Collider's `rn.javascript-test-tree` copies the
  installed workspace and fills each member with its sources, apart from the
  workspace the native build reads, so a JavaScript change reaches the tests
  without rebuilding anything native. The Linux SwiftPM lanes mount it and
  name it and Node in `NUCLEUS_REACT_TEST_TREE` and `NUCLEUS_NODE`. Tests
  find views by React Native's `nativeID` prop, which each host view carries,
  and bundle an application with `nucleus-react bundle` and the SDK's
  `hermesc` before loading it.

Gate: on every lane that builds React Native, a test presents an in-memory
scene holding a `ReactView` over a bundled test application and observes the
application's tree mounted under the view with its layout, a resize relayout
the surface, and a pressed `Pressable` reach JavaScript and change the tree.

## Phase 2 — Develop against a Metro server

Status: complete. `ReactApplicationTests` passed the served-application gate,
with Fast Refresh, LogBox, `/message` reload, and symbolicated exception
logging, on Linux arm64 in protected-main run 47876933885 on `6f231fa7`.

A `ReactView` loading from a Metro URL stays connected to the server, so an
application iterates without rebuilding, the way an agent driving the
application needs to.

- **Loading.** The view requests the development bundle for platform
  `nucleus` with Metro's multipart progress, shows the progress in a native
  banner, and evaluates the bundle as source under its URL, which
  `SourceCode` reports as the script URL. A bundle Metro cannot build shows a
  native error view naming Metro's message and file until the next reload.
- **Fast Refresh.** After the bundle evaluates, the view calls
  `HMRClient.setup` through the runtime's callable modules; React Native's
  own HMR client joins Metro's `/hot` socket and applies updates through
  `globalEvalWithSourceUrl`, which the runtime installs. React Refresh
  preserves component state where React does; an update that cannot apply
  reloads through `DevSettings`.
- **Development modules.** In development the runtime registers
  `DevSettings`, `DevLoadingView`, and `LogBox` against the view's
  development delegate: reload, the loading banner, and the LogBox surface.
  The runtime implements their codegen specifications itself, because React
  Native's C++ platform versions depend on its dev-server helper and
  OpenSSL. The [development mode plan](react-native-development-mode-plan.md)
  completes the rest of `DevSettings` and adds the developer menu, the
  element inspector, and React Native DevTools.
- **Errors and logs.** `LogBox.show` starts React Native's `LogBox` surface
  in a layer above the application's surface in the same view, and
  `LogBox.hide` stops it: a JavaScript error, warning, or failed update shows
  the message, the symbolicated stack, and the file, and clears when a fix
  applies.
- **Host log.** React Native's `console` polyfill writes through
  `nativeLoggingHook`, which logs each line at its level. The runtime takes
  React Native's always-available error pipeline
  (`useAlwaysAvailableJSErrorHandling`, whose release value is on): every
  uncaught exception, whether JavaScript reports it through
  `RN$handleException` or it escapes a native call into JavaScript, passes
  through one `JsErrorHandler`. A native listener on it logs the exception
  with its parsed stack before LogBox, registered after it, takes the error
  in development; from a Metro server that stack is first symbolicated
  through `/symbolicate`, so its frames name the application's sources.
- **Reload.** The view joins Metro's `/message` socket and reloads on its
  `reload` command, on `DevSettings.reload`, and on Command-R or Control-R.
  Reloading replaces the runtime and remounts the surface. When the socket
  drops it reconnects, and the first connection after a loss reloads.

Gate: a test starts `nucleus-react start` over a copy of a test application,
presents a `ReactView` loading from it, edits a component's source, and
observes the mounted tree change with its state preserved. It then introduces
a syntax error, observes the LogBox surface naming the file, fixes it, and
observes the surface stop. A `reload` sent through `/message` remounts the
application with its initial state. A component that warns and then throws
logs the warning at its level and the exception with a frame naming its
source file and line.

## Phase 3 — Export the React Native native stack

`sdk.export` carries `NucleusReactRuntime` and its closure on both platforms.

- **Archives.** Hermes, ReactCommon, the React C++ platform, yoga, folly,
  glog, fmt, double-conversion, worklets, and Reanimated merge into
  `libNucleusReactNative.a`: `NucleusReactNative.xcframework` on macOS and
  `NucleusReactNativeLinux.artifactbundle` with one Linux x86_64 archive.
  The header tree is the transitive include closure of the bridge sources and
  of React Native's public C++ API (every module umbrella header), taken from
  the compiler's dependency output as Skia's is.
  Both ship zipped in one Release named by their checksums.
- **Flavors.** Each platform exports both native flavors of Hermes and React
  Native: the release flavor and the development flavor with the debugger. A
  consumer's debug-configuration build links the development flavor and its
  release build links the release flavor.
- **Compiler.** `NucleusHermesCompiler.artifactbundle` holds `hermesc` for
  macOS arm64 and Linux x86_64, as an executable binary target.
- **Manifest.** The binary target replaces `reactNativeRuntimeLinkerSettings`:
  the root manifest states the remaining system libraries as typed
  `.linkedLibrary` settings, so the closure carries no `unsafeFlags`. The
  generated manifest requires the closure's package dependencies (`swift-nio`,
  `swift-nio-ssl`, `async-http-client`) `from:` the versions the monorepo
  resolves.

Gate: Collider host tests cover the extended closure and manifest; on macOS
and on Linux the consumer fixture resolves the export, builds a target
that imports `NucleusReactRuntime`, and compiles a C++ target that includes
every umbrella header with `RN_STRICT_API` defined.

## Phase 4 — Bundle JavaScript in the consumer's build

- **Plugin.** The SDK's `ReactBundlePlugin` build-tool plugin runs
  `nucleus-react bundle` under Node over the target's entry point and the
  package's installed `node_modules`, with the SDK's `hermesc`, producing a
  `.hbc` resource of the target.
  - It is a build command, not a prebuild command: its inputs are the
    target's JavaScript sources, `package.json`, and the lockfile, which
    stands for `node_modules`, so an unchanged rebuild does not bundle.
  - Metro runs with `watchman: false` and without a file watcher, keeps its
    cache in the plugin work directory, and runs with `TMPDIR` pointing
    there, because that directory is the only place the macOS plugin sandbox
    lets Metro and its transform workers write.
  - The lockfile stands for `node_modules`, so a local edit under
    `node_modules` that leaves the lockfile unchanged does not rebundle. The
    dependency patches live in the native build, so no supported workflow
    edits `node_modules` in place.
  - It fails when `node_modules` is absent, when `node` is not on `PATH`, or
    when any installed version differs from the SDK's version manifest. The export
    and the publisher write that version into the plugin when they choose it,
    as the publisher does into the documentation's base path.
- **Packages.** The export packs `@nucleus-os/app`, `@nucleus-os/window`, and
  `@nucleus-os/metro-resolver` at the snapshot's version, with workspace
  dependencies resolved to that version, beside the repository snapshot.
- **Consumer.** The consumer fixture gains a React Native application that
  installs those tarballs, builds through the plugin, and runs its bundle in
  a `ReactView` headlessly.

Gate: on macOS and on Linux the consumer installs the packed packages,
`swift build` produces its bytecode, and its test observes the application's
tree mounted.

## Phase 5 — Publish the runtime with the SDK

- The `publish-sdk` job publishes the React Native Release once per checksum,
  as it does Skia, and publishes the three npm packages at the version it
  chose for the SDK through npm trusted publishing from the `nucleus-sdk`
  environment. The packages publish before the version tag is pushed, so no
  tag names a version npm does not serve.
- The npm package names, the Release asset names, and the product names the
  runtime publishes come from the single product identity definition in the
  [runtime architecture](nucleus-runtime-architecture.md#product-identity).
- The `nucleus-sdk` skill in `sdk-package/skills` teaches the `ReactView`
  application shape, the plugin, and the version coupling.

Gate: on a machine with no Nucleus checkout, the consumer fixture installs the
published packages, resolves the published tag, builds, and runs on macOS and
Linux.

## Phase 6 — The `react-native-basics` sample

`nucleus-os/samples` gains `react-native-basics`, the React Native
counterpart of `ui-basics`: text, `TextInput`, `Pressable` controls, a
`ScrollView` list, and a Reanimated animation in a `Window` from
`@nucleus-os/window`. Its `Package.swift` depends on `nucleus-sdk` and applies
`ReactBundlePlugin`; its `package.json` and committed `bun.lock` pin `react`,
`react-native`, Reanimated, and the `@nucleus-os` packages at the SDK's
version. It carries no `platforms` file.

`tools/check-samples.sh` runs `bun install --frozen-lockfile` in a sample that
holds a `package.json` before resolving it, and the samples jobs on macOS and
Linux install the pinned Bun and Node.

Gate: after the next publication the samples check passes on macOS and on
Linux x86_64, and the user runs the sample on the Mac and under the
Nucleus compositor.

## Phase 7 — Application native modules and views

An application, and a library it installs, extends React Native through Nitro.

- **Products.** `NitroModules` joins the SDK's products and the supported
  public products in `AGENTS.md`, and the export carries it with Nitro's
  core headers in the header tree. The SDK
  version manifest names the fork's `@nucleus-os/nitro-core`,
  `@nucleus-os/nitrogen`, and `@nucleus-os/react-native-nitro-modules`.
- **Application packages.** The application template's local package holds
  its specs, its Swift and C++ implementations, and Nitrogen's committed
  output; `nucleus-react` runs Nitrogen for it.
- **Bundling.** `ReactBundlePlugin` runs Nitrogen over every spec in the
  target's dependency graph, fails on stale checked-in output, and collects
  the registrations it carries to `ReactView`.
- **Libraries.** The plugin follows the target's dependencies into library
  packages under `node_modules` exactly as into the application's own.

Gate: on macOS and on Linux the consumer fixture's application declares
a module and a view in its local package and installs a packed library that
ships a Swift and a C++ hybrid object for Nucleus. Its test calls a
synchronous method, awaits a promise, passes a callback, observes a thrown
Swift error as a JavaScript `Error`, observes a hybrid object released after
its JavaScript wrapper is collected, updates a view prop, receives a view
event in JavaScript, and observes the view sized by its content. Editing a
spec without regenerating fails `swift build` naming the stale file, and the
application's `tsc` passes over the generated declarations.

The `publish-sdk` job publishes the fork's three Nitro packages beside the
`@nucleus-os` packages, the `nucleus-sdk` skill teaches declaring Nitro modules
and views for Nucleus and shipping a library's Nucleus implementation, and
`react-native-basics` gains a Nitro module and a Nitro view it implements in
its own Swift and uses from its JavaScript. After the next publication the
samples check passes on macOS and on Linux x86_64.

## Phase 8 — WebGPU and React Native Skia

Applications draw custom graphics and run GPU compute through the libraries the
React Native ecosystem already uses for them: `react-native-webgpu`, which
exposes WebGPU to JavaScript and so runs TypeGPU and three.js's WebGPU renderer
(and React Three Fiber over it), and `@shopify/react-native-skia`,
whose canvases render through Skia Graphite on Dawn. Both drive one Dawn device,
sharing the code in `cpp/rnwgpu` that the two projects keep identical.

- **One Dawn device per application.** Collider builds Dawn at a pinned commit
  for macOS arm64 on Metal and Linux x86_64 on Vulkan, and the SDK exports it.
  The application's Dawn device is separate from NucleusUI's renderer: a canvas
  renders into a texture the platform shares with the renderer, an IOSurface on
  macOS and a DMA-BUF on Linux, and NucleusUI composites it as an external image
  in the view's frame, synchronized with the frame it belongs to.
- **One Skia.** The SDK's Skia is built with Graphite's Dawn backend beside its
  Metal and Vulkan ones, and React Native Skia compiles against it at the SDK's
  Skia milestone instead of linking its own prebuilt Skia. The milestone
  difference is carried as a `nucleus-os` fork of React Native Skia until
  upstream reaches the same milestone; no application binary contains two
  Skias.
- **Nucleus platform layers.** Each library's canvas is a Fabric component
  implemented for Nucleus, drawn from the main actor and driven by Reanimated
  on the UI thread as on iOS and Android. Neither library is a Nitro module;
  they bind through their own JSI host objects, so this phase also proves that
  a native library outside Nitro builds into a consumer application.

The engine's rendering stays on Slang through the
[typed shaders plan](nucleus-engine-typed-shaders-plan.md); WebGPU is for
applications.

Gate: on macOS and Linux x86_64, `react-native-basics` draws a React Native
Skia canvas with a path, an image filter, and an SkSL runtime effect animated
by Reanimated, and runs a TypeGPU compute shader through `react-native-webgpu`
whose result it renders, and a React Three Fiber scene on three.js's WebGPU
renderer; the application binary links one Skia; a canvas
updates in the same presented frame as the views around it.

## Phase 9 — Web Audio through react-native-audio-api

`react-native-audio-api` 1.0.2, Software Mansion's Web Audio implementation,
is the audio of every Nucleus application and game: its audio graph plays,
processes, and records sound, and nothing else in Nucleus or the engine mixes
audio. Its JavaScript and its C++ core run unmodified.

- **Devices.** Nucleus implements the library's `AudioPlayer` and
  `AudioRecorder` interfaces over Core Audio on macOS and PipeWire on Linux.
  Output follows the system's default device across changes and hot-plug,
  input opens the selected microphone, and the device list reports both. On
  macOS the first recording asks the user's permission through the system's
  prompt; Linux grants microphones to the session's user outside a sandbox
  portal, so permission reports granted there.
- **Module.** `AudioAPIModule` is a TurboModule of the React Native runtime
  beside Reanimated's modules, because the library resolves it through
  `TurboModuleRegistry`; `install` installs the library's bindings into the
  runtime. The audio session and audio focus, which are iOS and Android
  concepts, have no desktop counterpart, so their calls complete with no
  effect. Media notifications present through Now Playing on macOS and MPRIS
  on Linux.
- **Build.** Collider builds the library's C++ core at the version the
  workspace pins, from its npm native sources, with the Opus, Ogg, and Vorbis
  libraries it decodes with built from source, and the SDK exports them as it
  exports Reanimated. Upstream's Swift package downloads Apple-only prebuilt
  binaries, which Nucleus does not use. FFmpeg stays disabled, because the
  [engine product boundary plan](nucleus-engine-product-boundary-plan.md)
  admits no copyleft code into what applications link: WAV, FLAC, MP3, Opus,
  and Vorbis decode, and other formats fail with an error naming the format.
- **Threads.** The graph renders on the device's real-time callback thread.
  The JavaScript thread edits the graph and schedules parameter changes,
  which the library applies sample-accurately, so a blocked JavaScript thread
  never interrupts playback.

Gate: on macOS and Linux x86_64, `react-native-basics` plays an Opus file and
an oscillator through a biquad filter and a convolver, and keeps playing while
its JavaScript thread is blocked and when the default output device changes;
the same graph rendered through `OfflineAudioContext` matches reference
samples; on Linux a PipeWire virtual source records into a buffer that plays
back, and on macOS the user qualifies recording from the built-in microphone;
an MP4 audio file fails with an error naming its format.

## Phase 10 — three.js and React Three Fiber applications

A three.js or React Three Fiber application written for the web runs on
Nucleus with its scene code unchanged. Phase 8 supplies WebGPU and three.js's
`WebGPURenderer`; this phase supplies what such an application loads and how
it is driven, none of which React Native provides upstream either: React Three
Fiber's own React Native entry renders through `expo-gl`'s WebGL and loads
assets through `expo-asset` and `expo-file-system`, and three.js's compressed
asset decoders need WebAssembly and Web Workers, which Hermes does not have.

- **`@nucleus-os/three`** mounts a React Three Fiber root through its core
  `createRoot` on a `react-native-webgpu` canvas with `WebGPURenderer`,
  presents each rendered frame, and drives R3F's pointer events from React
  Native pointer events on the canvas, so `onClick`, `onPointerOver`, and
  raycasting work on meshes with a mouse, a trackpad, and touch. It depends on
  no Expo module. Orbit and pan controls are provided on React Native events,
  since drei's DOM controls cannot attach.
- **Assets resolve without Expo.** Bundled assets resolve through
  `Image.resolveAssetSource` and load with `fetch`, from Metro in development
  and from the application bundle in release.
- **Textures decode natively.** `createImageBitmap` on encoded bytes, which
  three.js's texture and glTF loaders call, decodes through NucleusUI's image
  pipeline in the Nucleus platform context, with the same formats and color
  handling as `Image`.
- **Compressed assets decode natively.** Draco geometry, KTX2 textures with
  Basis Universal transcoding, and meshopt-compressed buffers decode in C++
  Nitro modules off the JavaScript thread, installed as the decoders of
  three.js's `DRACOLoader`, `KTX2Loader`, and `MeshoptDecoder`, so a glTF that
  uses them loads through `GLTFLoader` unchanged.

Audio plays through Phase 9: three.js's `AudioListener`, `Audio`, and
`PositionalAudio` use the `react-native-audio-api` `AudioContext` the
application hands three.js through `AudioContext.setContext`.

Gate: on macOS and Linux x86_64, a sample loads a Draco-, KTX2-, and
meshopt-compressed glTF with PBR textures, an HDR environment, and a skinned
animation, plays a positional sound attached to one of its meshes, renders it
through React Three Fiber, answers `onClick` and hover
on its meshes and orbit, pan, and zoom from a trackpad, a mouse, and touch, and
reloads its scene code through Fast Refresh; the application contains no Expo
module.

## Phase 11 — Store data with react-native-mmkv

`react-native-mmkv` 4.3.2, a Nitro library, runs on Nucleus, so applications
and games store data with it. Nucleus prescribes no save format or location
beyond the library's default directory.

- **Nucleus platform.** Upstream implements the library's
  `MMKVPlatformContext` spec only for iOS and Android.
  `nucleus-os/react-native-mmkv` carries a Nucleus platform as commits on the
  upstream release it adopts: a `@Nucleus` Swift implementation of that spec,
  the SwiftPM package Nitrogen generates, and MMKV's C++ core built from
  source for macOS and Linux. `MMKVFactory`, which upstream already
  implements in C++ for every platform, is unchanged. The fork publishes as
  `@nucleus-os/react-native-mmkv` at the upstream version, which an
  application aliases as `react-native-mmkv`, as it aliases Nitro.
- **Directory.** `getBaseDirectory` returns `mmkv` under the application's
  support directory for its identifier: `~/Library/Application Support` on
  macOS and `$XDG_DATA_HOME` on Linux. `getAppGroupDirectory` returns none. An
  instance created with its own path stores there.

Gate: on macOS and Linux x86_64, the consumer fixture installs the fork under
the upstream name; stores and reads strings, numbers, booleans, and
`ArrayBuffer`s; observes a value-change listener; reads its values back after
the application restarts; and uses an encrypted instance and an instance at
its own path.
