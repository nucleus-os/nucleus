# Nitro plan

Status: active. Phase 1 is next. It follows Phase 6 of the
[React Native SDK plan](react-native-sdk-plan.md) and precedes its Phase 7, which publishes what Phases 1 and 2 build. Phases 3 and 4 precede the
[engine scripting plan](nucleus-engine-scripting-plan.md).

## Invariant

[Nitro](https://github.com/margelo/nitro) is the only way native code becomes
callable from JavaScript in Nucleus: Nucleus's own modules, an application's,
a React Native library's, and the engine's, in the React Native runtime and
in Worklets runtimes alike. Nucleus builds Nitro from `nucleus-os/nitro`, a
fork it owns.

- **The spec is the source of truth.** A native interface is a `.nitro.ts`
  `declare class` spec. Nitrogen generates the JSI glue and the Swift or C++
  interface it is implemented against, so JavaScript types and native code
  cannot disagree. No handwritten JSI, TurboModule spec, or Fabric codegen
  path remains.
- **Calls are synchronous JSI calls** with no bridge and no serialization.
  Native objects pass to JavaScript as objects with methods, are released
  when the JavaScript object is collected, and carry promises, callbacks,
  `ArrayBuffer`s, structures, and variants.
- **Nucleus is a platform of its own.** A spec selects its Nucleus
  implementation with `@Nucleus`, in Swift or C++, and that implementation
  runs on macOS and on Linux from the same source. A hybrid view is a NucleusUI
  view on both.
- **Each runtime has its own registry.** No process-wide registry exists.
  Nitrogen's generated registration returns a table of its hybrid classes,
  and the host builds a registry from the tables it chooses and passes it
  when it installs Nitro into a runtime, as Nucleus's `TurboModuleRegistry`
  is already one per runtime host. `getHybridClass`, `hasHybridClass`, and
  `getAllHybridClassNames` read only that runtime's registry, and a runtime
  never receives more than the runtime that created it. A hybrid object
  passed into a runtime works there whatever its registry holds, so the
  registry decides only what a runtime can create by name. A first-party
  application's host includes every class it links.
- **Nitro and the runtime ship together.** Nitro's native core is a product
  of the Nucleus SDK, built from the same revision as the React Native
  runtime, and its JavaScript packages publish at the SDK's version.

## Decisions

- **Nitro, not Nucleus's own binding macros.** The binding layer the engine
  scripting plan once described did not exist yet; Nitro already provides it,
  with a type system, lifetime model, views, test suites, and benchmarks, and
  React Native's native libraries are moving to it. A Nucleus-only layer
  would leave every library unable to reach Nucleus.
- **Its core is independent of React Native.** `nitro-core` runs on a bare
  Hermes runtime, which Nitro's standalone tests already do, so a Worklets
  runtime installs the same core as the React Native runtime.
- **A fork Nucleus owns.** Nitro V1 is at `1.0.0-alpha.0` (`d8c0fd3b1`,
  December 2026) and moving fast, and Nucleus needs changes upstream has not
  planned: a Linux platform, a NucleusUI view generator, and SwiftPM packaging
  against the Nucleus SDK. `nucleus-os/nitro` carries those changes as commits
  on top of the upstream release it adopts, and the repository pins it as the
  submodule `react-native/third-party/nitro`. Moving to a new upstream release
  is a phase of the build input currency plan, like any other input.
  Platform-neutral fixes, such as Linux portability of the core, are offered
  upstream so that rebasing carries less; the Nucleus platform stays in the
  fork.
- **The fork publishes under `@nucleus-os`.** It publishes
  `@nucleus-os/nitro-core`, `@nucleus-os/nitrogen`, and
  `@nucleus-os/react-native-nitro-modules` at the SDK's version. An
  application aliases `nitro-core` and `react-native-nitro-modules` to them,
  so a library that imports Nitro by its upstream names resolves the fork,
  and the SDK's version manifest pins them like `react-native`.
- **Implementations live in packages, not in the application target.** Swift
  that implements a spec imports Nitro's C++ through Swift's C++
  interoperability, which the targets Nitrogen generates enable. An
  application's own modules live in a local package of the application, and a
  library's in the SwiftPM package it ships, so the application target itself
  never enables C++ interoperability. The `NitroModules` product the SDK
  publishes carries no `unsafeFlags`, because SwiftPM refuses them in a
  remote package.

## Phase 1 — Fork Nitro and run its core on every Nucleus platform

- **Fork.** `nucleus-os/nitro` forks `margelo/nitro` at the V1 release
  commit, and the repository adds it as a submodule.
- **Portability.** The Swift and C++ core build on Linux: `Darwin` imports
  become platform conditionals, the main-queue dispatcher is replaced by a
  dispatcher the host supplies for each runtime, and SimdUTF builds for Linux
  x86_64. The flags that reach `unsafeFlags` today
  (`-clang-header-expose-decls` and the generated module map directory) are
  replaced by declarations SwiftPM accepts.
- **Registries.** `HybridClassRegistry` stops being a static map that
  autolinking fills from `+load`: generated autolinking returns its classes
  as a table, `install` takes the runtime's registry beside its dispatcher,
  and `NitroModulesProxy`'s lookups read only that registry.
- **Build.** The root package builds `nitro-core`'s C++ and Swift as the
  `NitroModules` product, against the React Native closure's JSI and Hermes,
  and `react-native-nitro-modules`' C++ into the React Native runtime.
- **Installation.** The runtime host registers a C++ `NitroModules`
  TurboModule that installs Nitro into the React Native runtime with a
  dispatcher on its JavaScript thread and a registry of every class the
  application links, so `NitroModulesProxy` exists before the application's
  bundle runs.

Gate: on macOS and Linux x86_64, Nitro's standalone
TypeScript suite passes in a host test over Hermes against its C++ test
objects; a React Native test application resolves a C++ hybrid object
through `NitroModulesProxy`; and a runtime whose registry omits a class fails
to look it up exactly as for an unregistered name, while an object of that
class created natively and handed to the runtime works there.

## Phase 2 — The Nucleus platform

- **Decorator.** `nitro-core` gains `@Nucleus`, taking `swift` or `c++`.
  Nitrogen generates a Nucleus implementation interface for each spec that
  declares one: Swift protocols bridged as on Apple, compiled for macOS and
  Linux.
- **Views.** A hybrid view's Nucleus implementation is a NucleusUI view.
  Nitrogen keeps its shared C++ shadow node and props and replaces the Apple
  `RCTViewComponentView` and `UIView` layer with a NucleusUI component the
  mount consumer creates and updates, so a hybrid view sizes, receives props,
  and dispatches events on both platforms.
- **Packaging.** Nitrogen's SwiftPM targets for Nucleus depend on the SDK's
  `NitroModules` product instead of React Native xcframeworks, and it emits
  each package's registration table, which the React Native SDK's bundling
  plugin collects for the host.

Gate: the standalone suite passes against the Swift test objects declared for
Nucleus, and the React Native test views, ported to `@Nucleus`, mount, take
props, and send events on macOS and Linux.

## Phase 3 — First-party modules on Nitro

Every first-party native module React Native code calls is a Nitro spec with
a Nucleus implementation, registered through Nitro rather than as a
TurboModule. The handwritten TurboModule classes, their codegen
specifications, and the handwritten JSI bindings in `NucleusReactRuntime` are
deleted. React Native's own core modules, which React Native's JavaScript
resolves through `TurboModuleRegistry`, stay TurboModules.

Modules that already exist move to Nitro specs: `NucleusHostCommand` and the
development support modules. Modules the `@nucleus-os` JavaScript packages
already call, which no native code registers yet, land directly as Nitro
specs over the NucleusUI services that own them:

- `WindowManager` and `Zoom` (`@nucleus-os/window`), over the NucleusUI
  window service.
- `AppMenuManager` and `ContextMenuManager`, over the NucleusUI menu service
  and the commands of Phase 1 of the
  [NucleusUI desktop foundations plan](nucleus-ui-desktop-foundations-plan.md).
  `AppMenuManager` registers each application menu item as a command under a
  stable ID in the application's namespace, handled in JavaScript, so it
  appears in the palette and takes user bindings. `ContextMenuManager`
  presents command items and choice items, and its promise resolves with the
  chosen choice's key; a choice registers no command.
- The `OverlayHostView` component behind `Modal`, a hybrid view over the
  NucleusUI popover service.
- Appearance, clipboard, linking, keyboard, and accessibility, each over an
  owning platform service; accessibility projects component props into the
  NucleusUI accessibility tree.

Until a module lands here, its JavaScript caller fails clearly: no native
code registers a fake success implementation.

Gate: the React Native runtime and Fabric test suites pass unchanged in
behaviour, and no Nucleus module outside React Native's core set retains a
handwritten JSI or TurboModule implementation.

## Phase 4 — Nitro in Worklets runtimes

- **Installation.** Nitro installs into every Worklets runtime an application
  creates with react-native-worklets, with that runtime's own dispatcher and
  the registry of the runtime that created it, or a subset its creator
  chooses, so promises and callbacks settle on the runtime that made the
  call. A runtime
  created over a queue its creator drains, as an engine's render thread does,
  dispatches through that queue.
- **Crossing runtimes.** Nitro registers a serializer for hybrid objects with
  Worklets' custom serializables, so a hybrid object a worklet captures
  arrives in the worklet's runtime as the same native object, with no manual
  boxing.
- **Synchronous callbacks.** A `Sync` callback created in a Worklets runtime
  runs synchronously when native code calls it on that runtime's thread, and
  returns its value.
- **Teardown.** Destroying a runtime releases the references native code holds
  into it, and a later call to a callback from that runtime fails with an
  error that names it.

Gate: a hybrid object created in the React Native runtime is captured by a
worklet, called in a Worklets runtime driven by its creator's queue, and its
promise settles there; a `Sync` callback from that runtime returns its value
to native code synchronously; a callback whose runtime was destroyed fails
with an error, not a crash.
