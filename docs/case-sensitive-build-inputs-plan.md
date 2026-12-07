# Case-sensitive build inputs plan

Status: active.

## Invariant

Every tree a Linux or Android compilation reads has case-sensitive names, as it
would on a Linux host. `/Library/Nucleus` is a case-sensitive APFS volume
holding the authoritative checkout, the Collider store, the builder state, and
the Actions runner, so every host bind mount a container receives is
case-sensitive at its source and no build depends on how a host file system
compares names. Collider refuses to run when the checkout or its store is not
case-sensitive, and no compiler flag compensates for storage semantics.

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

## Phase 2 — Move `/Library/Nucleus` onto a case-sensitive volume

`tools/macos-builder/adopt-case-sensitive-volume.sh` is a one-time host
operation, in the manner of `relocate-authoritative-checkout.sh`. It refuses to
run while a Collider run or an Actions job holds the builder, stops the runner,
its watchdog, the boot coordinator, and the builder's container service, and
renames the existing tree aside. It creates a case-sensitive APFS volume in the
system container, records it in `/etc/fstab` by volume UUID at
`/Library/Nucleus`, and copies the four trees onto it with ownership, modes,
ACLs, and extended attributes preserved. It then restarts the services and runs
`verify-nucleus-builder.sh`. The renamed tree is deleted only after the
protected-main sweep passes on the new volume. Provisioning creates the volume
on a fresh host before it creates anything under `/Library/Nucleus`.

Gate: after a reboot, `/Library/Nucleus` mounts from the case-sensitive volume;
`verify-nucleus-builder.sh` passes; an unchanged `collider test rn` reuses every
task it reused before the move, because no placement path changed.

## Phase 3 — Require case-sensitive storage and remove the warning workaround

The launcher and `collider doctor` check `pathconf(_PC_CASE_SENSITIVE)` for the
checkout root and the Collider root and refuse with the volume as the stated
remedy. The `-Wno-nonportable-include-path` flag in the native SDK compiler
configuration is deleted, so case mismatches fail Linux, Android, and macOS
compilations alike.

Gate: Collider's host test suites cover both answers of the check through an
injected file-system probe; the protected-main sweep passes with the flag
removed.

## Phase 4 — Stage npm native sources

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
graph`; `collider test rn` passes for both Linux architectures and the Android
build passes reading only the artifacts.
