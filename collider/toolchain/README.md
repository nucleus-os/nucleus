# Swift Toolchain Inputs

Bitmeadow builds with the official Swift toolchain of one release and carries no
fork of the compiler, SwiftPM, or SwiftBuild.

- `toolchain-inputs.json` pins that release and the other upstream archives
  the Linux role builds with, each by address and SHA-256: the swift.org
  Linux toolchain, swift.org's Android and Wasm Swift SDKs, the Android NDK,
  platform and build tools, and Gradle. No host installs any of them:
  Collider assembles each as a tree of the Linux environment when a task
  first reads it. macOS uses the selected Xcode's toolchain of the same
  release.
- `collider build wasm.input wasm.geometry wasm.time wasm.paint wasm.synchronization wasm.diagnostics wasm.resources wasm.foundation`
  verifies the Wasm SDK archive and extracts it
  into the task directory. The [execution check](../../docs/platforms/web/web-platform-qualification.md#browser-runtime)
  uses pinned headless Chromium. Neither requires a global SDK installation.
- `pkgconfig/` holds the pkg-config files for the first-party native
  libraries the Linux frameworks link, found through `PKG_CONFIG_PATH`.
- `linux-environment.json` declares the package trees of the
  [Linux environment](../../docs/collider/collider-architecture.md#linux-environment):
  the dated Ubuntu archive they come from, the packages each tree is for, and
  the links and files a package's installation scripts would have written.
  `collider environment pin` resolves it into `linux-environment.lock.json`,
  which fixes every package by version, path and SHA-256 and declares the
  digest each tree assembles to. It accepts the archive's indices only under
  a signature of `ubuntu-archive-keyring.asc`, Ubuntu's archive signing key.
  Every Linux build runs in a root of these trees.

A Linux task consumes the digest the lock declares of each tree its root
holds, and every tree mounts at one path on every host. Change a pin by the
[update procedure](../../docs/collider/collider-build-qualification.md#linux-environment-updates).
