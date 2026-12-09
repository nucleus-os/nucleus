# Build input currency

Status: complete. Phase 14 is superseded by the
[Skia and CEF upstream convergence plan](skia-and-cef-upstream-convergence-plan.md),
which owns the Chromium, CEF, and core Skia moves. The SDK no longer needs a
Swift 6.4.4 floor: the [Swift SDK distribution plan](swift-sdk-distribution-plan.md)
gives each platform a manifest section with its conditions already applied.

## Invariant

Every third-party input the Nucleus build consumes is acquired from an immutable
location, is pinned at a revision the build actually compiles or links, and
tracks upstream at a version chosen deliberately rather than by drift. Three
conditions are defects independent of whether the current build succeeds: an
acquisition URL whose content can be withdrawn upstream, a pinned revision that
no task builds, and a recorded resolution that differs from the one the
supported build path produces.

Under the [hosted CI plan](hosted-ci-plan.md) the runner images are the
toolchain: the Linux role builds with the `ubuntu-26.04` image's toolchain and
the declared Ubuntu packages, and the macOS role with the `xcode-27` image's
Xcode. Those inputs move with GitHub's images and are named in task identity;
this plan's rule governs every input Nucleus pins itself.

The five React Native C++ submodules (folly, glog, fmt, double-conversion,
fast_float) follow React Native's `gradle/libs.versions.toml` and are never
upgraded independently of it.

## Phase 1: Immutable target SDK package acquisition

Status: superseded. Phase 6 of the hosted CI plan deletes the assembled Swift
target SDK and its pinned Ubuntu package inputs.

## Phase 2: Builder image input currency

Status: complete. One Ubuntu snapshot timestamp governed every package the
builder image installed, with Node, Bun, and the NDK at their newest releases.
Phase 6 of the hosted CI plan deletes the builder image.

## Phase 3: Remove the unbuilt libxkbcommon vendoring

Status: complete. The submodule and its `.gitmodules` entry are gone, and
`core/third-party` holds only Skia.

## Phase 4: Continuous integration action currency

Status: complete. `actions/upload-artifact` is pinned by commit, and the
repository's action allowlist names that commit. Widen the allowlist before
pinning a new commit; the reverse produces a `startup_failure` with no job and
no annotation.

## Phase 5: Apple container stack currency

Status: complete. Collider and the container fork moved to Apple container
1.7.1 and containerization 0.54.0, and the `nucleus-os/containerization` fork
was deleted. Gate evidence: protected-main run 47567912765 at `093308c8`.
Phase 6 of the hosted CI plan deletes the Apple-container backend.

## Phase 6: Source-built native dependency currency

Status: complete. Wayland is at 1.26.0 with regenerated protocol bindings, and
the Tracy fork is rebased with its single Nucleus commit replayed.

## Phase 7: Swift host tooling alignment

Status: complete. swift-syntax and the SDK generator fork were already current;
`git describe` reports the oldest of the snapshot tags that share swift-syntax's
pinned commit, which made the pin read as older than it is.

## Phase 8: React Native and Hermes point release

Status: complete. React Native 0.87.1 and its matching Hermes landed; Phases
15 and 18 superseded the versions.

## Phase 9: Retire the 24.04 toolchain compatibility closure

Status: superseded by Phase 11.

## Phase 10: Restore protected-main verification and CI host currency

Status: complete. `actions/upload-artifact` is v7.0.2, pinned by commit. Gate
evidence: protected-main run 47646555775 at `6b3a6d4b`.

## Phase 11: Ubuntu and the Swift 6.4.3 release

Status: complete. The Linux build moved to the Swift 6.4.3 release closure
with LLVM 22 runtimes, CMake 4.5.1, and no `llvm-project` checkout, and
packaging no longer runs under fakeroot: every package format declares root
ownership itself. Nucleus targets Ubuntu 26.04 LTS at glibc 2.43, as the
[runtime architecture's Linux ABI contract](nucleus-runtime-architecture.md)
records. Gate evidence: protected-main run 47646555775 at `6b3a6d4b`.

## Phase 12: CMake 4

Status: superseded by Phase 11.

## Phase 13: SwiftPM package currency and closure hygiene

Status: complete. The root, Collider, and engine resolutions agree on every
package, and every direct pin is an exact release except swift-syntax, which
pins the 604.0.0 tag by revision because swift-binary-parsing 0.0.4 still
declares 603.x and only a root revision pin overrides that range.

## Phase 14: Chromium 158

Status: superseded by the
[Skia and CEF upstream convergence plan](skia-and-cef-upstream-convergence-plan.md).

## Phase 15: React Native 0.88

Status: complete. React Native 0.88.1, Hermes `hermes-v260318099.0.5`, React
19.3.1, and the reanimated 4.8.1 and worklets 0.14.1 releases landed, with
`react-native-wgpu` and `@shopify/react-native-skia` removed. Gate evidence:
protected-main run 47646555775 at `6b3a6d4b`.

## Phase 16: JavaScript tooling majors

Status: complete. TypeScript 7.0.2, ESLint 10.16, and Babel 8.1.5 landed;
`@babel/eslint-parser` parses TypeScript, and typescript-eslint and
eslint-plugin-react left. Gate evidence: format check, lint, and type-check
pass on `6b3a6d4b`, a conditional `useState` fails `react-hooks/rules-of-hooks`
in `.tsx` and `.js` files, and protected-main run 47646555775 passed.

## Phase 17: Native graphics currency

Status: complete. Tracy is at 0.15.0 and the vendored wayland-protocols at
1.50, with the compositor's advertised global versions unchanged. Gate
evidence: protected-main run 47646555775 at `6b3a6d4b`.

## Phase 18: React Native 0.89

Status: complete. React Native 0.89.0-rc.5 at `a4d413ac`, Hermes
`hermes-v260318099.0.9`, and Metro 0.88.1 landed. Every ReactCommon module
directory with public headers is an include root, as React Native's CMake
declares, and application and library native code compiles with
`RN_STRICT_API`. Gate evidence: protected-main run 47876933885 at `6f231fa7`.
