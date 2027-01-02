# Bitmeadow brand architecture

## Invariant

Bitmeadow names the underlying technology platform. Each product explains
what its audience can do with it. Keep public positioning independent of
implementation identifiers and the engineering sequence.

| Name | Intended meaning | Status |
| --- | --- | --- |
| Bitmeadow | Native application and graphics platform | Existing platform name |
| NuComp | Standalone Linux Wayland compositor | Working name only |
| Bitmeadow Shell | Replaceable first-party desktop UI and default companion to the compositor | Descriptive name for the existing shell |
| Bitmeadow SDK | Supported developer interfaces, tools and documentation | Existing SDK identity |
| Bitmeadow Engine | Real-time engine for games and applications | Longer-term commercial product direction |

## Naming decision

Use **NuComp** in proposals. The owner chose `nucomp` on 2026-12-19 as the
command that runs and controls a desktop session, which leaves `bitmeadow` to
the [application command-line tool](../distribution/bitmeadow-command-line-tool-plan.md).
That decision covers the command alone. The product name stays provisional,
and packages, services, paths and other executables keep their identifiers. Describe the user experience as a Linux desktop powered by
Bitmeadow. Identify the compositor, shell and session separately when their
distinction helps users understand behavior or report a problem.

Before adopting a name, record the decision owner, intended scope, review
of existing software and distribution names, command collisions, search
discoverability, domain and account availability, pronunciation and relevant
trademark review. Record the approved name or choose another candidate.
No availability or clearance is claimed here.

A public name can stand alone. Any change to installed identifiers needs
a separate technical decision under the [product identity contract](../architecture/bitmeadow-runtime-architecture.md#product-identity).
Account for session selection, packages, services, paths, persisted state,
tooling and existing installations together. No executable alias joins two
names.

An approved change moves every consumer of a contract together: sources,
installed names, repository coordinates and published versions. This table
describes the current names until their corresponding contracts change.

## Identifier map

The owner approved the platform name and its identifiers on 2027-01-01.

| Contract | Identifier |
| --- | --- |
| Swift modules and products | `Bitmeadow` prefix |
| Environment variables | `BITMEADOW_` prefix |
| Checkout and account state | `.bitmeadow`, `bitmeadow` leaves |
| Reverse-DNS names | `cloud.bitmeadow`, under the owned domain `bitmeadow.cloud` |
| Source and distribution | `bitmeadowhq/bitmeadow`, `bitmeadowhq/bitmeadow-sdk` |
| Build tool and desktop command | `collider` and `nucomp`, unchanged |

Every tracked source, installed name, workflow identity and published
version has carried these identifiers since 2027-01-02, when SDK 0.0.1 and
the command-line tool's v0.0.1 became the first versions under them and
[version numbering](../distribution/swift-sdk-distribution.md#decisions)
began again. The samples build from those versions on Linux, macOS,
Windows and the Web. One exception remains: the display driver fork's
branch and directory keep the earlier name until that fork changes.
