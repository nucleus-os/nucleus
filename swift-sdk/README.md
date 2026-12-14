# Swift Toolchain Inputs

Nucleus builds with the official Swift toolchain of one release and carries no
fork of the compiler, SwiftPM, or SwiftBuild.

- `toolchain-inputs.json` pins that release: the swift.org Linux toolchain
  archive `collider setup --install` installs in the account cache, swift.org's Android
  and Wasm Swift SDKs, and the Android NDK major the Linux role links against. macOS
  uses the selected Xcode's toolchain of the same release.
- `collider build wasm.input wasm.geometry wasm.time wasm.paint wasm.synchronization wasm.diagnostics wasm.resources wasm.foundation`
  verifies the Wasm SDK archive and extracts it
  into the task directory. The standalone [execution check](../docs/platforms/web/web-platform-qualification.md#swift-and-collider)
  uses the Swift release's WasmKit. Neither requires a global SDK installation.
- `pkgconfig/` holds the pkg-config files for the first-party native
  libraries the Linux frameworks link, found through `PKG_CONFIG_PATH`.

A task names the toolchain by its pinned release and digest, never by where it
was installed, as the [CI architecture](../docs/collider/ci-architecture.md) defines.
