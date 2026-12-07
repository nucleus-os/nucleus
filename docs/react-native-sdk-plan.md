# React Native SDK plan

Status: active. Phases 1 and 2 are implemented: `ReactView` and
`ReactBundle` are the public runtime surface, `Host` is deleted, and
`ReactApplicationTests` carries both gates over the `counter` test
application; their first CI run is the evidence still to record. Phase 2's
symbolication of logged exceptions through `/symbolicate` remains. Phases 1
and 2 run in in-memory scenes on every lane that builds React Native and
proceed beside Phases 1 and 2 of the
[React Native platform completion plan](react-native-platform-completion-plan.md),
whose JavaScript-driven gates they serve. Phase 3 onward follows the rest of
that plan, Phase 8 of the [macOS Metal app host plan](macos-metal-app-host-plan.md),
Phases 1 and 2 of the [Linux application host plan](linux-app-host-plan.md),
and Phase 7 of the [Swift SDK distribution plan](swift-sdk-distribution-plan.md).

## Invariant

A third-party React Native application builds on macOS and Linux from one
SwiftPM package that depends on the published `nucleus-sdk` and one
`package.json` that depends on the published `@nucleus-os` npm packages, with
nothing else from Nucleus. `swift build` produces an executable whose window
runs the application's JavaScript as Hermes bytecode; no step outside SwiftPM
and the JavaScript package manager's install is required.

- `NucleusReactRuntime` is a product of the published SDK on both platforms.
  Its public surface is a NucleusUI view that runs a React Native application
  in any scene, and the bundle source that view loads.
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
  `react`, `react-native`, `react-native-reanimated`, and
  `react-native-worklets`. The plugin fails a build whose installed version of
  any of them differs.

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
  an executable artifact bundle for macOS arm64 and Linux arm64 and x86_64.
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
- **Native modules stay first party.** The application uses the core
  components and Reanimated, whose native halves ship in the SDK. Native
  modules an application defines itself arrive with the Swift binding macros
  of the [engine scripting plan](nucleus-engine-scripting-plan.md); this plan
  adds no third-party codegen path.

## Phase 1 — Run a React Native application in any scene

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
  OpenSSL.
- **Errors and logs.** `LogBox.show` starts React Native's `LogBox` surface
  in a layer above the application's surface in the same view, and
  `LogBox.hide` stops it: a JavaScript error, warning, or failed update shows
  the message, the symbolicated stack, and the file, and clears when a fix
  applies. `console` output reaches the host log, and an exception's stack is
  symbolicated through Metro's `/symbolicate` before it is logged.
- **Reload.** The view joins Metro's `/message` socket and reloads on its
  `reload` command, on `DevSettings.reload`, and on Command-R or Control-R.
  Reloading replaces the runtime and remounts the surface. When the socket
  drops it reconnects, and the first connection after a loss reloads.

Gate: a test starts `nucleus-react start` over a copy of a test application,
presents a `ReactView` loading from it, edits a component's source, and
observes the mounted tree change with its state preserved. It then introduces
a syntax error, observes the LogBox surface naming the file, fixes it, and
observes the surface stop. A `reload` sent through `/message` remounts the
application with its initial state.

## Phase 3 — Export the React Native native stack

`sdk.export` carries `NucleusReactRuntime` and its closure on both platforms.

- **Archives.** Hermes, ReactCommon, the React C++ platform, yoga, folly,
  glog, fmt, double-conversion, worklets, and Reanimated merge into
  `libNucleusReactNative.a`: `NucleusReactNative.xcframework` on macOS and
  `NucleusReactNativeLinux.artifactbundle` with one archive per Linux
  architecture. The header tree is the transitive include closure of the
  bridge sources, taken from the compiler's dependency output as Skia's is.
  Both ship zipped in one Release named by their checksums.
- **Compiler.** `NucleusHermesCompiler.artifactbundle` holds `hermesc` for
  macOS arm64 and Linux arm64 and x86_64, as an executable binary target.
- **Manifest.** The binary target replaces `reactNativeRuntimeLinkerSettings`:
  the root manifest states the remaining system libraries as typed
  `.linkedLibrary` settings, so the closure carries no `unsafeFlags`. The
  generated manifest requires the closure's package dependencies (`swift-nio`,
  `swift-nio-ssl`, `async-http-client`) `from:` the versions the monorepo
  resolves.

Gate: Collider host tests cover the extended closure and manifest; on macOS
and on arm64 Linux the consumer fixture resolves the export and builds a
target that imports `NucleusReactRuntime`.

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

Gate: on macOS and on arm64 Linux the consumer installs the packed packages,
`swift build` produces its bytecode, and its test observes the application's
tree mounted.

## Phase 5 — Publish the runtime with the SDK

- The `publish-sdk` job publishes the React Native Release once per checksum,
  as it does Skia, and publishes the three npm packages at the version it
  chose for the SDK through npm trusted publishing from the `nucleus-sdk`
  environment. The packages publish before the version tag is pushed, so no
  tag names a version npm does not serve.
- The `nucleus-sdk` skill in `sdk-package/skills` teaches the `ReactView`
  application shape, the plugin, and the version coupling.

Gate: on a machine with no Nucleus checkout, the consumer fixture installs the
published packages, resolves the published tag, builds, and runs on macOS and
arm64 Linux.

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
both Linux architectures install the pinned Bun and Node.

Gate: after the next publication the samples check passes on macOS and on
Linux arm64 and x86_64, and the user runs the sample on the Mac and under the
Nucleus compositor.
