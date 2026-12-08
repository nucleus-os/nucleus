# Linux build sandbox

Collider runs every Linux and Android action of the Linux x86_64 role in an
offline bubblewrap sandbox over the host, as the
[CI architecture](../../docs/ci-architecture.md) defines. The host provides
swift.org's toolchain at `/opt/swift`, the Ubuntu packages named in
`tools/linux-packages.txt`, and the Android NDK at `/opt/android-ndk`; the
`sandbox.host-environment` task records that environment, and its record is
the identity every sandboxed build names.

- `entrypoint.sh` is the sandbox's command entrypoint.
- `swiftpm-overlay-inputs.json` pins the SwiftPM revision the overlay builds,
  and `assemble-swiftpm-overlay.sh` assembles it beside the host toolchain.
