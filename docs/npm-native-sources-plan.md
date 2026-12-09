# npm native sources plan

Status: active. Phase 1 follows Phase 10 of the
[NitroUI platform plan](nitro-ui-platform-plan.md), which removes the React
Native packages whose native sources the workspace compiles today.

## Invariant

C and C++ compilations consume third-party npm packages only through
**npm native sources**: an immutable, content-addressed artifact holding the
native subtrees each package contributes, identified by the package's name,
version, and lock-file integrity and by the digest of those subtrees. A change
to the JavaScript dependency closure that leaves every native subtree unchanged
leaves every native task identity unchanged, so it neither rebuilds native
code nor invalidates products fetched by task identity. No native compilation
reads the JavaScript workspace.

## Phase 1: Stage npm native sources

The `nitro-ui/` workspace's recipes declare, for each npm package whose native
sources a compilation reads, the subtrees it reads. A host action reads them
from the installed workspace and publishes the npm native sources artifact,
identified by each package's lock-file entry and subtree digest. The macOS,
Linux, and Android SwiftPM invocations name that artifact, and the JavaScript
workspace leaves every native compilation's inputs. Nitrogen's output is
checked in beside its specs, so no generation step joins them.

Gate: a lock-file change confined to JavaScript tooling (TypeScript, ESLint, or
a Rolldown plugin) leaves every native task identity unchanged in `collider
graph`; the NitroUI platform tests pass on Linux x86_64, and the Android build
passes reading only the artifact.
