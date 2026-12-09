# Swift Toolchain Inputs

Nucleus builds with the official Swift toolchain of one release and carries no
fork of the compiler, SwiftPM, or SwiftBuild.

- `toolchain-inputs.json` pins that release: the swift.org Linux toolchain
  archive `collider setup --install` installs in the account cache, swift.org's Android
  Swift SDK, and the Android NDK major the Linux role links against. macOS
  uses the selected Xcode's toolchain of the same release.
- `linux-builder-toolset.json` is the SwiftPM toolset every Linux build passes,
  selecting `ld.lld`.
- `pkgconfig/` holds the pkg-config files for the first-party native
  libraries the Linux packages link, found through `PKG_CONFIG_PATH`.

A task names the toolchain by its pinned release and digest, never by where it
was installed, as the [CI architecture](../docs/ci-architecture.md) defines.
