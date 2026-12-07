# Linux Distribution Portability Plan

Status: active

## Invariant

Nucleus produces one Linux runtime artifact, for x86_64. The same artifact runs
unchanged across supported glibc-based systemd distributions. Distribution
packages install that artifact and satisfy its host integration requirements;
they never select a different build, patch Nucleus, or introduce a
distribution-specific runtime path. Linux arm64 is not a supported target.

This plan owns the portable runtime and host-capability contract. The
[Linux package distribution and update plan](linux-package-distribution-and-update-plan.md)
owns native package archives, signed repositories, package-manager updates, and
the removal of Collider's product-installation commands.

The supported Linux platform requires:

- x86_64;
- glibc 2.43 or newer, the ABI of Ubuntu 26.04 LTS, the baseline the build
  links against;
- DRM/KMS, GBM, udev, and libinput;
- a Vulkan loader and a driver satisfying Nucleus's required Vulkan features;
- Wayland and Xwayland;
- libseat with either seatd or logind;
- D-Bus;
- PAM; and
- systemd user services.

Systemd is part of the initial platform contract. Supporting a distribution that
uses another service manager requires a concrete product requirement and a later
replacement of the systemd-dependent session boundary. It does not add alternate
code paths to this plan.

## Current State

The compositor, window manager, shell, and session protocol are Linux-facing and
contain no essential Ubuntu product architecture. Collider now declares glibc
2.43 as the minimum Linux ABI and classifies the supported ELF closure by SONAME
as either artifact-owned or host-owned. Unknown dependencies fail staging and
validation.

The baseline is 2.43 because Ubuntu 26.04 LTS is the target distribution and
the release the builders and target sysroot are built from: a payload binds the
sysroot's symbol versions and requires them wherever it runs. An LTS baseline
is the one developers run, the one GitHub hosts runners for, and the one
swift.org publishes toolchains for. A distribution older than that is not
supported, which excludes Ubuntu 24.04 LTS and earlier, Debian 13, and
RHEL 10. The host-owned TLS closure is OpenSSL 3 (`libssl.so.3`,
`libcrypto.so.3`), which 26.04's curl links.

- the target Swift SDK is published as `nucleus-linux-glibc-2.43.sdk` beneath
  each architecture triple;
- Ubuntu 26.04 packages remain pinned SDK assembly inputs but do not appear
  in installed SDK paths or metadata;
- SDK and runtime validation reject glibc imports newer than `GLIBC_2.43`;
- the official Swift runtime and Nucleus-owned native libraries are
  artifact-owned;
- glibc, libstdc++, libgcc, graphics, input, seat, PAM, and service-manager
  libraries are host-owned by explicit SONAME;
- runtime staging uses the ownership contract regardless of the dependency's
  filesystem location;
- host actions resolve and acquire the exact SwiftPM and Bun dependency closures;
  OCI actions run on the host-only Apple container network with DNS disabled and
  compile, test, assemble, and package only mounted inputs;
- Debian/Ubuntu, RPM-family, and Arch-family adapters translate the common
  capability contract into runtime-only dependencies, PAM stacks, standard
  integration paths, and complete removal manifests;
- installation emits a common host-integration payload containing immutable
  systemd, Wayland-session, and PAM templates plus machine-readable host
  requirements; and
- PAM authentication requires the dedicated `nucleus` service without a
  fallback.

The Ubuntu package closure is a build input, not a valid definition of the
Nucleus Linux runtime contract. Filesystem location is also not a valid ownership
rule for an ELF dependency.

## Phase 1: Define the Linux ABI Contract

Status: complete

Declare the minimum supported glibc version and the host-owned ELF SONAME set in
Collider. The contract covers both arm64 and x86_64 and is identical for every
supported distribution.

Classify runtime dependencies into exactly two groups:

1. Artifact-owned libraries ship in the Nucleus runtime. This includes the
   official Swift runtime and native libraries built and owned by Nucleus.
2. Host-owned libraries remain external because they represent the operating
   system, hardware stack, or security policy. This includes glibc and its dynamic
   loader, the libstdc++ and libgcc that Ubuntu 26.04 sets the floor for, Vulkan drivers, DRM and GBM device integration, udev, libinput,
   libseat providers, PAM modules, and other explicitly named platform libraries.

Record the required SONAME and ABI expectations for every host-owned library.
Reject unclassified dynamic dependencies. Remove filesystem-prefix inference from
runtime dependency ownership.

Gate satisfied: Collider explains the owner of every staged ELF dependency from
its SONAME without consulting where the builder installed it. The runtime ELF
report records the minimum glibc ABI and the owner of every direct dependency.

## Phase 2: Establish a Distribution-Neutral Target SDK

Status: complete

Replace the Ubuntu Noble runtime ABI baseline with a Nucleus Linux SDK whose
identity states the architecture and minimum Linux ABI rather than the package
distribution used to assemble it.

The SDK contains:

- the declared glibc baseline and dynamic-loader contract;
- current headers for the required Linux, Wayland, Vulkan, and graphics APIs;
- the official swift.org Swift target runtime and overlays;
- libstdc++ and libgcc for the target architecture; and
- link-time representations of every explicitly host-owned library.

Package archives may remain pinned source material for SDK assembly, but their
distribution names do not appear in installed SDK paths or artifact identities.
Collider validates the resulting sysroot rather than assuming that its source
packages imply the required ABI.

Gate satisfied: both architecture lanes resolve the distribution-neutral SDK
path, generated metadata contains no distribution identity, and SDK validation
rejects produced executables or artifact-owned runtime libraries importing a
glibc symbol newer than the declared minimum.

## Phase 3: Make Runtime Staging Deterministic

Status: complete

Change runtime staging to follow the ownership contract from Phase 1.

Collider copies every artifact-owned transitive dependency into the staged
runtime regardless of its location inside the builder. It leaves every
host-owned dependency external regardless of whether an incidental copy exists
outside a conventional system directory. It fails on basename collisions,
unclassified dependencies, absolute dependency paths, unresolved relocations,
and undeclared ABI requirements.

All executables retain origin-relative runpaths. Artifact-owned libraries retain
origin-relative lookup within the runtime's `lib` directory. The staged tree does
not embed builder paths, target-SDK paths, container paths, or distribution names.

Gate: rebuilding the same source and inputs in independently provisioned builders
produces the same runtime dependency closure.

Gate satisfied: runtime staging classifies every dependency by the Phase 1
SONAME contract, copies the entire artifact-owned transitive closure regardless
of its source path, leaves host-owned libraries external, rejects unclassified
and colliding dependencies, rewrites origin-relative runpaths, and validates the
resulting ELF closure. Focused staging tests exercise closure copying, runpath
rewriting, collision rejection, ABI enforcement, and privilege-boundary
dependency restrictions.

## Phase 4: Separate Runtime Layout from Host Integration

Status: complete

Keep the relocatable generation-based runtime layout as the only installed
product layout. Move host integration outputs into an explicit installation
payload alongside that runtime.

The common payload owns:

- Nucleus executables and artifact-owned libraries;
- session launch scripts;
- the systemd user-unit template;
- desktop and compositor session entries;
- the private D-Bus session requirement;
- the dedicated Nucleus PAM service template; and
- machine-readable host capability requirements.

The systemd unit resolves the active runtime prefix without embedding a candidate
generation path. The session launcher continues to construct the private D-Bus,
Wayland, and XDG environment. It does not call a distribution package manager.

Replace the fallback to the generic `login` PAM service with a required `nucleus`
PAM service. Distribution integration installs an appropriate policy for that
service; the shell and helper do not infer a substitute.

Nucleus configuration and control services remain direct children of the native
session supervisor. They are not D-Bus-activated services, so the payload does
not install a second activation authority for them.

Gate: the common installation payload can be placed under an arbitrary absolute
prefix and validated without Ubuntu package metadata.

Gate satisfied: the generation-based runtime now carries its session launcher,
session validator, immutable systemd, Wayland-session, and PAM templates, and
machine-readable host requirements. Distribution adapters render the templates
against the stable active prefix while leaving the runtime artifact unchanged;
arbitrary-prefix rendering has direct coverage. The host requirements derive
their glibc and ELF library contract from the same source as runtime staging and
contain no distribution identity. The shell defaults to the `nucleus` PAM
service, and both the shell and helper reject an empty service instead of falling
back to `login`.

## Phase 5: Add Distribution Packaging Adapters

Status: complete

Create packaging adapters that translate the common host capability contract into
distribution-native package dependencies and filesystem integration. Begin with
Ubuntu/Debian packaging, then add RPM-family and Arch-family packaging in that
order.

Each adapter performs only these responsibilities:

- declare package-manager dependencies for host-owned capabilities;
- install or reference the common Nucleus runtime payload;
- install systemd, desktop-session, and PAM integration files in the
  distribution's standard locations;
- establish the required seat and device-access policy; and
- remove those integration files cleanly when the package is removed.

Delete `compositor/packages/ubuntu.txt` after its remaining information has moved
into the Ubuntu/Debian adapter. No distribution adapter supplies compiler or
development packages to the product at runtime.

Gate: every adapter consumes the same architecture artifact and contains no
source-build logic.

Gate satisfied: the runtime installation publishes deterministic Debian, RPM,
and Arch package manifests beside each content-addressed generation. Every
manifest names the same complete artifact digest, maps that artifact into one
generation-based `/opt/nucleus` layout, installs the systemd user unit, Wayland
session entry, and distribution-native PAM policy in standard paths, declares
only runtime capability packages, and lists every owned path for clean removal.
Behavioral coverage stages and removes package roots from the manifests. The old
Ubuntu development-tool inventory is deleted rather than becoming runtime
package policy.

These manifests are the completed portability adapter contract. They are not
end-user packages. Native `.deb`, `.rpm`, and `.pkg.tar.zst` production and
repository enrollment proceed only through the Linux package distribution and
update plan.

## Phase 6: Qualify One Artifact Across Distributions

Status: deferred until Nucleus is distributed to Linux users, with the signed repository snapshots Phase 5 of
the [Linux package distribution and update plan](linux-package-distribution-and-update-plan.md)
produces.

Activation gate: the Linux package distribution and update plan has emitted the
native packages and local repository snapshots consumed by this phase.

Current progress: the ARM64 Linux product and test graph passes in the canonical
builder. `collider build linux-runtime` now publishes the staged runtime as a
content-addressed, host-visible generation together with its distribution package
manifests. Its ELF closure is assembled from direct `DT_NEEDED` entries, resolves
the target SDK before the bootstrap toolchain, binds the host's libstdc++
without carrying a C++ standard library, and passes relocation and offline host-integration validation. No
cross-distribution result is claimed yet. Every matrix environment consumes this
published output by digest; none invokes SwiftPM, a native build action, or an
external network.

Begin this qualification only after the Linux package distribution and update
plan emits the native packages and local repository snapshots consumed by the
matrix. Package installation, upgrade, rollback, signing-key transition, and
removal qualification belong to that plan; this phase remains focused on one
unchanged runtime artifact across host distributions.

Build the artifact once. Exercise that exact staged artifact in a sequential
runtime matrix of workflow `container:` jobs on hosted `ubuntu-26.04`
runners, each image pinned by digest, containing:

1. Ubuntu 26.04 LTS, the minimum supported glibc ABI;
2. the newest Ubuntu release;
3. the current Fedora release; and
4. Arch Linux, the rolling distribution.

Each environment validates:

- ELF loading and relocation;
- Swift and C++ runtime availability from the staged artifact;
- systemd user-unit validity;
- private D-Bus session construction;
- PAM service discovery without performing an interactive authentication;
- Wayland and Xwayland process discovery;
- libseat backend discovery;
- Vulkan loader and ICD discovery; and
- compositor, shell, and supervisor startup through noninteractive lifecycle
  tests.

The matrix does not rebuild Nucleus and does not maintain distribution-specific
expected binaries. Failures identify either a violated platform contract or an
incorrect packaging adapter.

Gate: the same artifact digest passes the complete runtime matrix.

## Phase 7: Complete Hardware Qualification

Status: deferred until Nucleus is distributed to Linux users, after Phase 6.

Run the already-qualified artifact on the Linux build host's x86_64 hardware.
Validate DRM master acquisition and release, input discovery, seat pause and
resume, Vulkan device creation, display hotplug, Xwayland, shell lifecycle,
locking, suspend, resume, and clean shutdown.

Hardware qualification records the graphics driver, kernel, seat provider, and
distribution, but none becomes an artifact selector. A driver-specific failure
is fixed at the Vulkan or kernel boundary and then requalified with the same
runtime contract.

Gate: the artifact passes physical compositor-session qualification without
distribution-specific Nucleus code or build outputs.

## Completion State

Ubuntu is the link baseline and the physical qualification environment, not
the definition of the Linux product. Nucleus has one source graph, one Linux ABI
contract, one x86_64 artifact, one relocatable runtime layout, and small
distribution adapters that own only host integration.

Non-systemd support remains out of scope until it is a real product target. When
that requirement exists, it replaces the systemd-dependent session and D-Bus
transport boundary directly; it does not layer another optional session path over
the completed design.
