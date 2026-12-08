# Linux host environment

Collider runs every Linux and Android action of the Linux x86_64 role natively
at its real paths, each command in its own network namespace, as the
[CI architecture](../../docs/ci-architecture.md) defines. The host provides
swift.org's toolchain at `/opt/swift`, the Ubuntu packages named in
`tools/linux-packages.txt`, and the Android NDK at `/opt/android-ndk`. The
`sandbox.host-environment` task records that environment, and its record is
part of the identity of every Linux task.
