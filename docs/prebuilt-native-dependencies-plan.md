# Prebuilt Native Dependencies Plan

Status: active.

## Invariant

Protected main never compiles third-party native code. Skia, Hermes, and the
React Native C++ core (folly, glog, fmt, double-conversion, fast_float,
ReactCommon, yoga, worklets, reanimated) arrive as prebuilt, attested
artifacts, one per dependency and platform, keyed by a **fingerprint** of the
inputs that decide their bytes. Nucleus's own native code -- the Graphite and
text bridges, the React runtime and its C++ bridge -- stays in the build that
changes with it.

A prebuilt carries its static libraries, its executables (`hermesc`), and every
header a consumer compiles against, laid out as the consumer's search paths
name them. Consumers read the prebuilt in place of the checkouts and build
directories they read before; no consumer reads a third-party native checkout.

Collider owns both sides. The **producer** graph builds a prebuilt from source
and packages it; only `.github/workflows/native-deps.yml` publishes it. The
**consumer** graph -- every build, test, and SDK task -- fetches a prebuilt by
its fingerprint and never schedules the producer.

## Fingerprint

A fingerprint is the digest of a declared, ordered list of named values, and
nothing else:

- the commit each third-party submodule's gitlink pins in the index;
- the content of each file that decides the build: the React Native
  `package.json`, `bun.lock`, and `patches/*`, the repository's
  `core/swiftpm/cmake/reactnative/CMakeLists.txt`,
  `tools/merge-static-archives.sh`, and `swift-sdk/toolchain-inputs.json`;
- the recipe's build arguments (gn and CMake arguments, ninja targets,
  definitions) as strings;
- the target platform, and for macOS the Xcode major version and deployment
  target;
- a recipe revision integer, raised in the change that alters build logic the
  values above do not capture.

The runner's installed package versions, tool binaries, and Xcode minor
versions are deliberately not inputs: a prebuilt is valid for every consumer
whose declared inputs match. That is the property task identity cannot give
these builds, because identity follows the runner image and rebuilt them on
every image update. Producer and consumer compute the fingerprint with the same
function, from a checkout that need not contain the submodules.

## Artifacts

| Name | Platforms | Contents |
|---|---|---|
| `skia` | `macos-arm64`, `linux-x86_64`, `android-arm64` | `lib/` with the archives `skiaArchives(for:)` names, including `libicu.a`; `include/skia/` holding the header files of Skia's `include`, `src`, and `modules` and of every DEPS checkout, in Skia's source layout |
| `react-native` | `linux-x86_64` | `lib/rn/{release,development}/` with Hermes, glog, and the React Native runtime archives; `lib/rn/support/`; `bin/hermesc`; `include/` with the header trees `rn.native-sdk` links today, except the two Nucleus-owned ones |

Each prebuilt is one OCI artifact in `ghcr.io/nucleus-os/native-deps`, tagged
`<name>-<platform>-<fingerprint>`, with one tar layer, attested by
`native-deps.yml` on `refs/heads/main`. The tag is the only version a prebuilt
has: producer and consumer are deployed independently, which is the stated
reason it exists.

A consumer installs a prebuilt once into
`<cache>/native-deps/<name>/<platform>/<fingerprint>` and links the SDK paths
consumers read (`render/`, `rn/`) to it. An installed fingerprint is never
fetched again. A developer changing a dependency builds the producer locally
with `collider build native-deps`, which installs into the same place under the
new fingerprint, so the consumer graph uses it without a registry.

## Phase 1: Fingerprints and the Consumer Fetch

Add `NativeDependency` (name, platform, fingerprint inputs) and the fingerprint
function to Collider, with the definitions of `skia` and `react-native` in their
recipes. Add the consumer task `native-deps.<name>.<platform>`: its identity is
the fingerprint, its action installs the prebuilt from the local install or the
registry (verifying the attestation as the product store does), and its outputs
are the SDK paths the render and React Native SDK tasks publish today.

Gate: Collider's tests cover the fingerprint (stable for equal inputs, changed
by a gitlink, patch, argument, or revision change, and computable without
submodules) and the install (an installed fingerprint makes no request; a
missing one is fetched, verified, and unpacked atomically).

## Phase 2: The Producer Graph and Its Workflow

Move the Skia and React Native native build tasks, Skia's DEPS
materialization, the gn and ninja downloads, and Hermes's ICU edge into a
`native-deps` component whose packaging task assembles each artifact's tree and
publishes it. `native-deps.yml` runs as a reusable workflow: per platform it
lists the fingerprints the registry lacks, builds only those, publishes, and
attests. `ci.yml` calls it after admission, and every verify job waits on it;
with nothing missing it finishes in about a minute.

Gate: a `native-deps.yml` run publishes all four artifacts, and a second run
over the same revision builds nothing.

## Phase 3: Consumers Read Prebuilts

Point every consumer at the installed prebuilts: the SwiftPM search and link
paths, the render and React Native SDK publication, the macOS XCFramework
assembly, and the Linux Skia SDK bundle, whose header discovery reads the
prebuilt tree. Delete the consumer graph's edges to the producer, the
`core-skia-source-materialization` storage, and the third-party native
submodules from `ci.yml`'s checkout. Collider's planner tests assert that no
consumer entrypoint reaches a producer task.

Gate: protected main's sweep fetches every prebuilt, builds no third-party
native code, and passes; `ci-architecture.md` and `collider-architecture.md`
state the producer/consumer split, and this plan is complete.
