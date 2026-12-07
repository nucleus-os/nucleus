# Case-sensitive build inputs plan

Status: active.

## Invariant

Every tree a Linux or Android compilation reads has case-sensitive names, as it
would on a Linux host. Every Linux and Android compilation runs on the Linux
x86_64 build role, on a Linux file system, and macOS runs none once Phase 7 of the
[Linux x86_64 build host plan](linux-x86-64-build-host-plan.md) lands, so no
build depends on how a macOS file system compares names. First-party source is
case-exact, because a misspelled include fails `-Wnonportable-include-path` on
macOS and fails to resolve on Linux. No compiler flag compensates for storage
semantics.

C and C++ compilations consume third-party npm packages only through
**npm native sources**: an immutable, content-addressed artifact holding the
native subtrees each package contributes, identified by the package's name,
version, and lock-file integrity and by the digest of those subtrees. A change
to the JavaScript dependency closure that leaves every native subtree unchanged
leaves every native task identity unchanged. React Native code generation
output is its own artifact. No container mounts the JavaScript workspace for a
native compilation.

## Phase 1 — Qualify case sensitivity through container mounts

Status: complete. Apple `container` 1.7.1's virtiofs mounts preserve the source
volume's name comparison: inside an Ubuntu 26.04 container, a file under
`ReactCommon/react/` on a case-sensitive APFS image does not resolve as
`ReactCommon/React/`, and on a case-insensitive image it does. The
case-insensitive behavior is what let reanimated 4.8.1's
`__has_include(<React/RendererCore.h>)` probe against `ReactCommon` alias the
`react` directory in the guest and fail correctly spelled includes under
`-Wnonportable-include-path`.

## Phase 2 — Move the stores onto a case-sensitive volume

Status: superseded. Under the [hosted CI plan](hosted-ci-plan.md) macOS runs no
container compilation, so no case-sensitive macOS volume is needed.

## Phase 3 — Stage npm native sources

The React Native recipe declares, for each npm package with native sources, the
subtrees compilations read: `react-native`'s `ReactCommon`, `React`, and
generated FBReactNativeSpec sources; `react-native-reanimated`'s `Common/cpp`
and `Common/NativeView`; and `react-native-worklets`' `Common/cpp`. A host
action reads them from the installed workspace and publishes the npm native
sources artifact, identified by each package's lock-file entry and subtree
digest. Code generation publishes the generated native sources as their own
artifact. The native SDK's include links and the Linux and Android SwiftPM
invocations name these artifacts; the JavaScript workspace and the codegen
root leave every native compilation's mounts.

Gate: a lock-file change confined to JavaScript tooling (TypeScript, ESLint, or
Babel) leaves every React Native native task identity unchanged in `collider
graph`; `collider test rn` passes on Linux x86_64 and the Android build passes
reading only the artifacts.

## Phase 4 — Remove the warning workaround

The `-Wno-nonportable-include-path` flag in the native SDK compiler
configuration is deleted, so case mismatches fail Linux, Android, and macOS
compilations alike.

Gate: the protected-main sweep passes with the flag removed.
