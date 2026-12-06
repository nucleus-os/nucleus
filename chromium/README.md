# CEF

The `cef` component produces Linux arm64 and x86_64 binary distributions of the
Chromium Embedded Framework from one exact source generation, for applications
and games that embed a browser engine. The supported command surface is:

```sh
collider doctor cef
collider bootstrap cef
collider build cef
collider test cef
```

`chromium` remains an accepted spelling of the component. `bootstrap` prepares
host-owned downloads and source. `build` compiles, packages, and validates both
architectures. `test` executes the focused Ozone/Viz suites for both
architectures. Architecture selectors, package-only modes, source-update
bypasses, and ad hoc GN overrides are unsupported.

## Source and network boundary

`source.lock.json` selects exact commits and trees in the genuine `nucleus-os`
Chromium, CEF, ANGLE, Skia, V8, and Dawn forks and the canonical `depot_tools`
commit. It has no format version; a source update replaces the complete lock.

Collider maintains bounded shallow object caches for the selected Chromium and
CEF repositories under the CEF cache root. It also keeps a source-ID-scoped
private candidate when dependency synchronization is interrupted, so the next
invocation resumes the same gclient checkout instead of downloading it again.
Collider first synchronizes the Linux target graph and runs the
source-generation hooks with native macOS tools. After CEF translation is
complete, a second host-side, no-hooks synchronization materializes the
official Linux x86_64 GN, Ninja, Siso, and other build-host inputs. A narrow
CIPD adapter substitutes the selected Linux host platform while the macOS CIPD
client performs every download. Collider then runs DevTools' source-pinned
Rollup synchronization script so its Linux x86_64 native module replaces the
macOS hook result. Collider also installs the Linux Chromium clang and arm64 and
amd64 sysroots, resolves the V8 builtins PGO profile used by both targets, and
verifies all selected commits and trees before atomically publishing the source
generation. The resulting provenance binds the source lock, build-host
platform, DEPS graph, compiler, sysroots, PGO profiles, and clean repository
identities.

Every network operation runs on the macOS host. Builder containers receive the
published source as a read-only filesystem image and the downloaded inputs as
read-only mounts, and run with networking disabled. `depot_tools` remains a
host-only acquisition input; container builds invoke the source-pinned Linux
Siso executable directly. Collider never applies patches, runs CEF's patcher,
adopts a dirty checkout, or repairs a published generation.

## Build workspaces and concurrency

Each architecture has an independent GN output volume and compiler-cache
volume. These Collider-owned persistent EXT4 workspaces contain only
reconstructible intermediates. The source generation and final publications
remain ordinary host files; no Ninja output is written through a host bind
mount.

The two build branches are independent and compile together when resources
are available. Native build systems retain responsibility for incremental
invalidation, and ccache persists across ephemeral containers and interrupted
runs.

Both targets use Chromium's official Linux x86_64 host tools inside the arm64
builder VM. macOS 27 Intel binary translation executes those tools. The builder
includes the declared amd64 runtime libraries required by both checked-in and
generated host executables. They generate arm64 or x86_64 target code according
to each branch's GN configuration; no x86_64 Linux distribution or x86_64 VM is
booted.

CEF disables Chromium's allocator shim and BackupRefPtr because `libcef.so`
loads into another process. It builds with LLD, Siso, ccache, ThinLTO, native
Wayland, Graphite/Dawn/Vulkan, and no SwiftShader compositor fallback.

## Publication and validation

Each output volume contains `.nucleus-built-build.json`, binding its target
architecture, source provenance, resolved `args.gn`, Chromium clang, sysroot,
and PGO profile. Packaging rejects a missing or stale identity before copying
the bounded distribution into an immutable host generation.

CEF publishes beneath `artifacts/cef/linux-arm64` and
`artifacts/cef/linux-x86_64` in Collider's artifact root. Each target has its
own validated `current-release` symlink.

Artifact validation uses the matching Chromium target sysroot and dynamic
loader. CEF validation cross-compiles, links, and runs a real consumer for each
target. The focused Ozone and Viz suites build beside `libcef` in the same
target-specific output volume, so they exercise the Ozone/Wayland path CEF
renders through with the arguments CEF ships with.

No package consumes the CEF distribution yet; an application embedding CEF
consumes the published distribution directly.

Live Wayland, GPU, media, sandbox, and hardware behavior remain explicit
user-owned qualification after automated build and test gates.
