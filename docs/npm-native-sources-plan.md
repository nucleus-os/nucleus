# npm native sources plan

Status: active.

## Invariant

C and C++ compilations consume third-party npm packages only through
**npm native sources**: an immutable, content-addressed artifact holding the
native subtrees each package contributes, identified by the package's name,
version, and lock-file integrity and by the digest of those subtrees. A change
to the JavaScript dependency closure that leaves every native subtree unchanged
leaves every native task identity unchanged, so it neither rebuilds React
Native's native code nor invalidates products fetched by task identity. React
Native code generation output is its own artifact. No native compilation reads
the JavaScript workspace.

## Phase 1: Stage npm native sources

The React Native recipe declares, for each npm package with native sources, the
subtrees compilations read: `react-native`'s `ReactCommon`, `React`, and
generated FBReactNativeSpec sources; `react-native-reanimated`'s `Common/cpp`
and `Common/NativeView`; and `react-native-worklets`' `Common/cpp`. A host
action reads them from the installed workspace and publishes the npm native
sources artifact, identified by each package's lock-file entry and subtree
digest. Code generation publishes the generated native sources as their own
artifact. The native SDK's include links and the Linux and Android SwiftPM
invocations name these artifacts; the JavaScript workspace and the codegen
root leave every native compilation's inputs.

Gate: a lock-file change confined to JavaScript tooling (TypeScript, ESLint, or
Babel) leaves every React Native native task identity unchanged in `collider
graph`; `collider test rn` passes on Linux x86_64, and the Android build passes
reading only the artifacts.
