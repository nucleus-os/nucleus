# Platform identity migration plan

Status: deferred until the owner records an approved public name and
identifier map in the [brand architecture](../strategy/bitmeadow-brand-architecture.md).
The current [product identity](../architecture/bitmeadow-runtime-architecture.md#product-identity)
governs existing installations.

Change each identity with every consumer of that contract. Preserve
user work, attribution, verifiable history and the ability to reproduce
previous results. Use one installed identity at a time. Keep this work
independent of rendering, application and desktop milestones.

## Phase 1 — Inventory contracts and rehearse recovery

Build a case-insensitive inventory of tracked paths and contents, including
dotfiles, generated inputs and the separate SDK, CLI and samples. Include
source tree roots, package identifiers, native symbols, domain strings,
commands, public URLs and binary asset metadata. Compare against current
installer output, consumer manifests and the desktop file inventory.

For each match record its producer, consumers, target spelling and test.
Distinguish a rename, a retained external contract and an immutable
historical reference. Preserve upstream identifiers, licenses, statutory
notices, published tags, signatures and recorded evidence. Review binary
assets from their editable masters. Check case folding, path collisions,
reserved identifiers and installed command conflicts.

**Gate.** Capture a working pinned external client, clean installation and
synthetic populated profile. Restore the original versions from backups
and compare records, permissions and checksums. Map every writable path
before changing it.

## Phase 2 — Establish source and artifact identities

Change the definitions first and regenerate derived files. Land each
producer with its clients, paths, fixtures and documentation.

| Boundary | Change together |
| --- | --- |
| Swift and native libraries | SDK facades, product and target names, Sources and Tests directories, imports, generated bindings, public declarations, symbols, C headers, module maps, linker inputs, resource names and API baselines |
| Build and tools | Collider module graph, Go module and imports, command source directory, help, executable, installers, package discovery, build keys, test selectors, generated skills and IDE integration |
| Platform adapters | Android namespaces, JNI and Gradle outputs, Apple bundles and entitlements, Windows libraries, Linux integration and browser bindings |
| Published inputs | SwiftPM package identity and plugin references, archive names and checksums, Web descriptor and loader, CLI discovery, samples, DocC and release tooling |

Follow the [SDK publication contract](swift-sdk-distribution.md#publication-contract).
Stage a breaking API and ABI transition using the generated package.
Keep build tools such as Collider, separate commands such as `nucomp`
and upstream protocol names independent. Keep distinct module names where
shortening one would collide with a toolchain module.

**Gate.** Compare the candidate against the saved interface inventory.
Explain every removed name. Verify an external client can build and run
with the new imports on each supported destination, including the verified
Web archive. Reject a mismatched descriptor or binary. Never rewrite an
existing package version.

## Phase 3 — Migrate the installed system

Update the [session contract](../desktop/session/bitmeadow-session-contract.md),
session selector, shell and compositor basenames, helpers, PAM policy,
service units, IPC addresses, reverse-DNS names, environment variables,
package conflicts, XDG locations and owned filesystem leaves as one set.
Check updates to signed application IDs with the issuing platform before
changing them. Document any identity that must remain for upgrades.

Stop writers. Inventory and back up configuration and persistent user
data. Migrate each supported version once, respecting ownership and
permissions. Reject conflicting destinations and leave the original
recoverable until verification succeeds. Reset disposable caches and
checkout state. Recreate runtime state at startup. Ship no aliases,
fallback reads or second session entries.

**Gate.** Test clean install, upgrade, interruption, retry, conflicting
paths, uninstall and restoration of the previous build with its matching
profile. Compare data, login, lock, launch, session selection, permissions
and configuration. A failed migration must preserve the backup.

## Phase 4 — Verify independent distribution

Update source coordinates, fork references and documentation hosts in
all consumers. Check protected workflow identities, package permissions,
product-store references and attestation verification against the
[CI architecture](../collider/ci-architecture.md). Require fresh evidence
under the new identity. Do not relax signer checks to reuse old outputs.
Regenerate examples, documentation, plugin catalogs and installation
instructions. Move branded filenames with their links and anchors.

**Gate.** From clean checkouts verify submodules, tool setup, graph,
builds and affected suites, generated SDK and CLI installation, samples
and a browser deployment. Verify the old evidence against its original
identity. Run `tools/check-hygiene.sh docs` and repeat the inventory.
Resolve every unexpected match. Record explicit exceptions and restore
the last verified artifacts and profile if distribution checks fail.
