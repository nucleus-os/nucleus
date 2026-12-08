# Nucleus Swift Target SDKs

This component assembles the Swift SDKs Nucleus cross-builds Linux and Android
products with. It compiles no Swift runtime and no toolchain: every target
carries the official swift.org runtime for its release, and each platform
links its own C++ standard library, libstdc++ on Linux and libc++ on Android.

`target-sdk-inputs.json` pins what gitlinks cannot represent, for one Swift
release:

- the signed swift.org macOS toolchain package that provides the host tools;
- the official Android artifact bundle;
- the official swift.org Linux toolchain archive for each architecture, from
  which only the target half (`usr/lib/swift`, `usr/lib/swift_static`,
  `usr/lib/clang`, and `usr/include`) is unpacked;
- each architecture's Ubuntu 26.04 LTS package closure, resolved through one
  `snapshot.ubuntu.com` timestamp, which forms the sysroot: glibc, libstdc++,
  libgcc, and the system libraries Nucleus links, such as Vulkan, PAM, DRM, GBM,
  systemd, input, udev, seat, xkbcommon, XCB, fontconfig, and FreeType.

Collider assembles the SDK on macOS itself. Each architecture's packages merge
into one sysroot, with absolute symbolic links made relative and `lib` and
`lib64` pointing into `usr`; the official runtime's target half is laid over
it, and Collider writes the triple's `swift-sdk.json` and `toolset.json` and
adds the first-party pkg-config files. The result is one `nucleus-swift-6.4-linux` bundle with
arm64 and amd64 triples, beside the official Android bundle wired to the pinned
NDK. A generation is validated by cross-linking a consumer for Linux arm64,
Linux amd64, Android arm64, and Android amd64 before it is activated; target
binaries never execute on the Mac.

The official Linux runtime does not annotate `Synchronization.Mutex` for
ThreadSanitizer; the
[runtime architecture](../docs/nucleus-runtime-architecture.md) records that
known issue.

Run from any directory in the clone:

```sh
collider build swift-sdk --rebuild
collider status swift-sdk
```

The active generation lives under
`$XDG_CACHE_HOME/nucleus/swift-target-sdks/current`. Collider publishes the
two artifact-bundle links through `~/.swiftpm/swift-sdks`. A generation is
named by a digest over the inputs file, the generator gitlink, the host
toolchain, the NDK, the pkg-config files, and the validation fixture; while
those are unchanged, Collider reuses the active generation without downloading,
assembling, or validating it again. The native sysroot facet is named by the
Ubuntu packages, the pkg-config files, and the generator alone, so a new Swift
release leaves every C and C++ build's identity in place.
