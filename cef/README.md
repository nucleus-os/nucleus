# CEF

The `cef` component consumes CEF's official binary distributions. Nucleus
builds no Chromium. [`distribution.json`](distribution.json) pins the release,
and the [CEF qualification plan](../docs/cef-qualification-plan.md) states the
contract and what remains to qualify.

```sh
collider bootstrap cef   # acquire every pinned archive
collider build cef       # package and validate every target
```

`collider build cef` publishes one directory per target under Collider's
artifact root, `cef/<target>`:

- **Linux arm64 and x86_64:** the minimal distribution with SwiftShader removed,
  debug information stripped from `libcef.so`, and `Resources` linked beside
  it. `entrypoint.sh` packages it in the native builder, checks that
  `libcef.so` needs only `linuxHostLibraries` and the target's loader, and links
  an external consumer for the target.
- **macOS arm64:** the minimal distribution with SwiftShader removed from the
  framework. The host links and runs an external consumer from an application
  bundle's layout, which the framework's install name assumes.

## Moving to a new release

1. Pick the release from `https://cef-builds.spotifycdn.com/index.json`.
   `cefVersion` is its `cef_version`, and each target's `sha1` and `size` are
   its `minimal` file entry.
2. Download each archive, check its SHA-1, and record its SHA-256.
3. Record the CEF and Chromium commits the archive's `README.txt` states.
4. Update `linuxHostLibraries` if `libcef.so`'s `DT_NEEDED` entries changed.
   Packaging fails on any library it does not declare.
