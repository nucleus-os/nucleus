# Prebuilt Native Dependencies Plan

Status: superseded by the [Go Collider rebuild](collider-go-rebuild-plan.md).
Skia's macOS, Linux, and Android prebuilts are ordinary Go tasks keyed by
their pinned sources, recipe, and declared tools, published to the product
store like every product, so protected main compiles Skia only when one of
those changes. The React Native prebuilt is dropped with React Native; Hermes
`static_h`, Starlight, and Worklets arrive as prebuilt tasks in the rebuild's
Phase 6. This record describes the Swift Collider's `native-deps` component
and leaves with it at the cutover.

## Invariant

Protected main's verification never compiles third-party native code. Skia,
Hermes, and the React Native C++ core (folly, glog, fmt, double-conversion,
fast_float, ReactCommon, yoga, worklets, reanimated) arrive as prebuilts, one
per dependency and platform, keyed by a **fingerprint** of the inputs that
decide their bytes. Nucleus's own native code -- the Graphite and text
bridges, the React runtime and its C++ bridge -- stays in the build that
changes with it.

A prebuilt carries its static libraries, its executables (`hermesc`), and every
header a consumer compiles against, laid out as the consumer's search paths
name them. Consumers read the prebuilt in place of the checkouts and build
directories they read before; no consumer reads a third-party native checkout.

Collider owns both sides, in the `native-deps` component. Each recipe
contributes its dependencies' definitions and builds. The **consumer** task
`native-deps.<name>.<platform>` installs a prebuilt into
`<cache>/native-deps/<name>-<platform>/tree`; every build, test, and SDK task
reads that tree. The **producer** side -- the recipe's build, exporting into
`<cache>/native-builds/<name>-<platform>`, and the packaging task
`native-deps.package.<name>.<platform>`, writing
`<cache>/native-deps/<name>-<platform>/builds/<fingerprint>` -- is reached only
by `collider build native-deps`. `collider bootstrap native-deps` reaches only
the consumers, which never depend on the producer side, so a local build runs
`build` and then `bootstrap`. A consumer runs on the role that builds its
prebuilt.

## Fingerprint

A fingerprint is the digest of a declared, ordered list of named values, and
nothing else:

- the commit each third-party submodule's gitlink pins in the index;
- the content of each file that decides the build, such as
  `swift-sdk/toolchain-inputs.json`, and for React Native its `package.json`,
  `bun.lock`, `patches/*`, `core/swiftpm/cmake/reactnative/CMakeLists.txt`, and
  `tools/merge-static-archives.sh`;
- the recipe's build arguments (gn and CMake arguments, ninja targets, archive
  lists) and pinned toolchain versions, such as the Android NDK's, as strings;
- the dependency's name and platform;
- a recipe revision integer, raised in the change that alters build logic the
  values above do not capture.

The runner's installed package versions, tool binaries, and Xcode minor
versions are deliberately not inputs: a prebuilt is valid for every consumer
whose declared inputs match. That is the property task identity cannot give
these builds, because identity follows the runner image and rebuilt them on
every image update. Producer and consumer compute the fingerprint with the same
function, from a checkout that need not contain the submodules.

The consumer task's identity is the fingerprint alone, so the task product
store is the registry: a consumer is fetched by identity like any task, and
protected main's attested product serves every machine whose declared inputs
match. Executed instead, it installs the local producer build for its
fingerprint, and with none fails naming `collider build native-deps`.

## Artifacts

| Name | Platforms | Contents |
|---|---|---|
| `skia` | `macos-arm64`, `linux-x86_64`, `android-arm64` | `lib/` with the archives `skiaArchives(for:)` names, including `libicu.a`; `include/skia/` holding the header files of Skia's `include`, `src`, `modules`, and `third_party`, and of every DEPS checkout, in Skia's source layout |
| `react-native` | `linux-x86_64` | `lib/rn/{release,development}/` with Hermes, glog, and the React Native runtime archives; `lib/rn/support/`; `bin/hermesc`; `include/` with the header trees `rn.native-sdk` links, except the two Nucleus-owned ones |

## CI

Each of `ci.yml`'s verify jobs runs `collider bootstrap native-deps` before
verifying, a product fetch per fingerprint whose products verification reads
anyway; only when one misses does it check out the native sources and run
`collider build native-deps` and `collider bootstrap native-deps` again, which
build, package, install, and publish the missing prebuilts. Producing in the
verify job rather than a job of its own spares every run a job's setup when
nothing is missing, and it stays in `ci.yml` because the product store accepts
only products attested by `ci.yml` on `refs/heads/main`.

## Phase 1: Skia

Landed: `NativeDependency` and its fingerprint; the `native-deps` component
with its consumer and packaging tasks; Skia's three prebuilts; the render SDK
links, SwiftPM search and link paths, macOS XCFramework assembly, Linux Skia
SDK bundle, and Hermes's ICU reading the installed tree; the CI jobs above.
Collider's tests cover the fingerprint (stable for equal inputs; changed by a
gitlink, file, argument, or revision; computable without submodules),
packaging and install, and that `verify all` reaches no Skia build, DEPS
materialization, or gn and ninja download while `build native-deps` reaches
every one.

Gate met: protected main's `native-deps` jobs published and attested the three
Skia prebuilts, and run 48177252631's `native-deps` jobs fetched all three and
built nothing, with no verify job building Skia.

## Phase 2: React Native

Move Hermes, glog, the React Native C++ runtime, and its support libraries
behind a `react-native` prebuilt for `linux-x86_64`: the recipe contributes the
dependency to the `native-deps` component, its builds export under
`native-builds`, and `rn.native-sdk` links the installed tree. Hermes reads ICU
from the Skia prebuilt.

Landed: the `react-native` dependency, fingerprinted by its submodule pins,
`package.json`, `bun.lock`, `patches`, the CMake project, and the build
arguments; Hermes, the support libraries, and the C++ build exporting under
`native-builds`; `rn.native-sdk` linking the installed headers and libraries;
and Hermes reading the Skia packaging task's build rather than the installed
tree, so `build native-deps` needs nothing installed. Collider's tests cover
the Hermes and native SDK dependencies and that `verify all` reaches no React
Native producer.

Gate: protected main's sweep builds no React Native C++ or Hermes, and the
planner test covers the React Native producer tasks.

## Phase 3: Checkouts

libwayland is Ubuntu's (`libwayland-dev`, `libwayland-bin`) rather than a
prebuilt, and its submodule is gone.

Landed: `tools/checkout-pinned-submodules.sh --without-native-sources` leaves
out `core/third-party/skia`, Hermes, folly, glog, fmt, fast_float, and
double-conversion, listed in `tools/native-source-submodules.txt`, and every CI
job checks out and runs `collider-setup.sh` that way. A verify job checks them
out only in its build step, when a prebuilt is missing. Planning
reads none of them: Skia's DEPS is parsed when its materialization and
source view run, and the macOS targets take Skia's headers from the prebuilt's
`include/skia`, not the checkout. `react-native/third-party/react-native`
stays, because the JavaScript packages and codegen read it.

Gate: protected main's sweep passes without those submodules;
`ci-architecture.md` and `collider-architecture.md` state the producer and
consumer split, and this plan is complete.
