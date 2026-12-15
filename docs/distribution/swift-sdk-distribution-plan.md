# Swift SDK distribution plan

Status: active. Phases 1 through 5 established the original SDK. Phase 6
needs a repeat check of retained documentation and Phase 7 is underway.
[Frameworks Phase 7](../frameworks/nucleus-frameworks-plan.md)
owns the ABI and binary packaging transition. This plan owns generated
SwiftPM consumption, published documentation and Linux qualification.

## Runtime compatibility

The reviewed [native API and ABI](../architecture/system-architecture-qualification.md#baseline-review)
define the external contract for the next SDK. Keep Swift availability
for actual host APIs. A source package resolves its runtime together
with its sources. For independent shared deployment, declare an ABI
family and minimum Nucleus runtime in application metadata readable
before loading code. Default to the SDK version linked. Require a
consumer check against any lower minimum. Reject an incompatible family
or insufficient runtime before initialization and identify the required
installation. Query capabilities for optional device features. Qualify
the Wasm artifact against its own loader, entry points and imports.

## Invariant

Third-party applications consume Nucleus as a published SwiftPM package and
nothing else: no path into a checkout, no build-store location, no flags passed
on the command line.

- The published package is generated from one protected-main monorepo revision
  and is never edited by hand. Source changes are made only in the monorepo.
- It lives in its own repository, `nucleus-os/nucleus-sdk`. Each release is one
  commit and one semantic-version tag, annotated with the monorepo revision it
  was generated from.
- Its manifest declares only the public products. It carries no
  `unsafeFlags`, so SwiftPM accepts it as a version-pinned remote dependency.
- The first SDK delivered Swift sources and native binary dependencies.
  At the next publication macOS consumes verified XCFrameworks and Linux
  consumes sources plus native artifact bundles. Verify every downloaded
  asset by digest before making its version available.

### Web distribution

The [Web SDK gate](../platforms/web/nucleus-web-platform-plan.md#phase-6--deliver-the-web-sdk)
adds target-conditioned Swift sources to the same product and pins the
loader, runtime and resources compatible with that release. Keep application
linking and site assembly separate from SDK publication. Verify an external
SwiftPM manifest with the selected Swift SDK, a checkout-free static link
and a served app with a matched loader. A manifest runs on the build machine.
Prove destination selection when one Linux builder builds both Linux
and Wasm. Host `#if os()` alone cannot select that cross-build. Verify
that a standalone consumer links no JS runtime and a browser build
ships one copy of the [selected bridge](../platforms/web/web-platform-qualification.md#browser-bindings).
Test documentation and availability on the published version.
Preserve native consumers without Web tooling. Linux and DocC
qualification proceed on their existing gates.

## Decisions

- **A generated repository, not the monorepo.** SwiftPM depends on source only
  through a git repository or a package registry. Depending on the monorepo
  would clone it with every submodule, leave it with no manifest to resolve,
  since Collider's declarations describe Nucleus's own build, and put SDK
  versions in the monorepo's tag namespace.
- **Not a registry.** A registry dependency resolves only after each consumer
  configures the registry for its scope, and registries serve source archives
  only, so the native binaries need asset hosting regardless. GitHub hosts no
  Swift registry. If signed releases become a requirement, a self-hosted
  Forgejo or a managed Cloudsmith registry replaces the generated repository;
  only the publication step changes.
- **Product scope.** `Nucleus` and `NucleusFoundation` on macOS first.
  `NucleusDesktop` and the Linux products join in Phase 7.
  `NucleusNitroUI` and `NitroModules` join on both platforms through
  the [NitroUI SDK plan](../frameworks/nitro-ui/nitro-ui-sdk-plan.md).
  Add `Nucleus` for browser applications at [Web distribution](#web-distribution).
  Review additional products independently for that target.
- **Binary targets only in the generated manifest.** SwiftPM refuses to load a
  manifest whose local binary target is missing. Nucleus's own build has no
  manifest and links the native libraries Collider supplies; only the
  generated manifest declares binary targets.
- **Co-development.** A consumer's manifest names only the published URL. A
  developer changing Nucleus and a consumer together points that URL at a local
  export with a SwiftPM mirror or `swift package edit`, both per-machine
  configuration outside the consumer's committed sources.

## Phase 1 — Express the public closure without unsafe flags

Complete. The macOS application and Foundation closure passed manifest
checks without unsafe flags. Keep the generated manifest acceptable as
a versioned remote dependency.

## Phase 2 — Export the macOS SDK

Complete. Collider produced the platform manifest, source closure and
native asset. Preserve local snapshots as isolated SwiftPM repositories
with distinct identities for changed contents.

## Phase 3 — Consume the export as a third party

Complete. The external consumer resolved through a local mirror and ran
on protected main. On hardware its window displayed the Metal 4 producer
frame through ExternalImageView.

## Phase 4 — Move Homo Infinitus onto the SDK

Complete. An isolated build linked Cutaway against snapshot 8536fcd5
using the exact SDK URL through a local mirror. Keep consumer checkout
paths out of published manifests.

## Phase 5 — Publish from protected main

Complete for the first SDK. Run 47703404228 published 0.1.0 from
a8dce04b. Isolated consumers resolved the tag without a mirror, loaded
39 shader functions and passed the downstream suite of 62 tests. The
[GPU split](../architecture/system-architecture-qualification.md#gpu-product-and-viewport) replaces that
shader consumer before the next public ABI baseline.

### Publication contract on resumption

- The generated tree is pushed to `nucleus-os/nucleus-sdk` as one commit on
  `main` and an annotated tag `0.N.0` naming the monorepo revision, where `N`
  is one more than the highest published. Until 1.0 every release may break
  source compatibility. A tree identical to the latest version's publishes
  nothing.
- Publish binary assets once per checksum. Generated remote targets use
  the verified asset URL and checksum. Local paths stay in snapshots.
- The version tag is pushed last, after the asset is downloaded through its
  public URL and its checksum matches, so no tag names an unreachable binary.
- Only a verified push at main's tip publishes. Rerun the push workflow
  to retry a failed publication. The publish job reads the tip after
  taking the serialized publication slot. Publication runs in a job separate
  from verification, so the verifying job never holds the credential. The credential is a GitHub App installed only on
  `nucleus-os/nucleus-sdk` with contents write, whose token is minted per run
  from a private key available only through the main-only `nucleus-sdk`
  environment. The job receives the verified bundle as a run artifact rather
  than building it. It does not depend on the Linux package release authority,
  version reservation, or signing identities, so the engine never waits on
  Linux product delivery.
- Each version exercises the external consumer and the reviewed revision
  of `nucleus-os/samples` on Ubuntu and on macOS under the declared and
  newest installed stable Xcode. CI reads the samples without changing
  their tracked pins. Update the samples revision in CI as examples evolve.

From `collider/`, set `NUCLEUS_SAMPLES_REVISION` to the full samples commit
and run `collider --go-tool test -v -count=1 -timeout 80m -run '^TestSamples$' ./internal/fixture`.
By default the test exports the host slice and configures a temporary
SwiftPM mirror. Set `NUCLEUS_SDK_VERSION` to a published tag for a clean
public resolution. Each package builds with automatic resolution disabled
after selecting that version. Run its tests and the headless SDK clients.
The Mac consumer exercises GPU and Foundation. Linux adds desktop and
session contracts.

The native samples include Pelagia, Orbit Studio and Field Notes. Field
Notes uses a packaged survey and application support storage. The Web
qualification fixtures retain their browser-specific host and probe code.
Consolidate the shared app sources when [Web distribution](#web-distribution)
can build the external packages for a browser.

Verify staged and published consumers with independent SwiftPM cache,
security and configuration directories. The published check must work
without a checkout or mirror.

## Phase 6 — Publish the SDK documentation

Status: active. Check the newest site and a retained older site through
Pages after the first framework publication.

Every published version carries a DocC site of the SDK's supported surface,
served from the SDK repository's GitHub Pages at
`https://nucleus-os.github.io/nucleus-sdk/<version>/documentation/`, with the
site root redirecting to the newest version.

- **The documented surface is what the products re-export.** The products are
  facades, so their own symbol graphs repeat other modules' symbols without
  their doc comments. The site documents each module reachable from a product
  through `@_exported` imports, under its own name, and the products
  themselves contribute only the landing page.
- **Docs are built the way a game sees the SDK.** The SDK builds cleanly only
  as a dependency, so `sdk.docs.macos-arm64` builds a host package that
  depends on the supported macOS products from the local snapshot, with the compiler
  emitting public symbol graphs for every module. Nothing in the generated
  manifest changes: there is no documentation plugin dependency for games to
  inherit.
- **Links cross modules.** Modules convert in dependency order, each with its
  dependencies' archives, so a `NucleusUI` declaration naming `Rect` links to
  `NucleusGeometry`. `docc merge` combines them under a synthesized "Nucleus SDK"
  landing page, and DocC's static-hosting transform writes the site.
- **Only the publisher knows the version.** The site is built with the base
  path `nucleus-sdk/NUCLEUS-SDK-VERSION`. The docs action fails if that
  placeholder appears in any file but an HTML page, so the publisher's
  substitution in HTML pages alone is complete; the publisher fills it in
  once it has chosen the version.
- **The release bundle carries the site** packed as `docs.tar.gz`, because
  DocC names operator pages with characters such as `:` that artifact
  transports reject. The publisher unpacks it, accepting only plain files and
  directories, and pushes it after the version tag: an orphan commit on the SDK repository's
  `gh-pages` branch holding the newest five versions' sites, a root page
  redirecting to the newest, and `.nojekyll`. The branch holds no history, so
  the repository does not grow with every publication. The App's contents
  permission covers the push; Pages serves the branch.
- **Articles live beside the code.** A module's `<Module>.docc` catalog in the
  monorepo carries its articles and overview into the site. Every docs build
  logs each module's documented and total public symbols, leaving out
  compiler-synthesized members; coverage is reported, never a gate. New or
  changed public API is documented in the same change, and a dedicated pass
  over the engine and app basics, with a getting-started article, follows
  the first downstream scene integration after the [GPU split](../architecture/system-architecture-qualification.md#gpu-product-and-viewport).
- **The package carries an agent skill.** `sdk-package/` holds the files the
  generated package carries at its root: its README, a hand-written
  `nucleus-sdk` skill for agents building on the SDK, and the Claude Code
  plugin manifests that make the SDK repository a marketplace. Each published
  version carries the skill matching its API, so a project pins both with
  `nucleus-os/nucleus-sdk#0.N.0`. The plugin has no version field: Claude Code
  identifies it by commit, and a stamped version would make every publication
  differ from the last. A generated API index joins the skill with the
  documentation pass that follows engine core Phase 3, when coverage makes it
  worth reading.

Gate: the newest published version's site loads from GitHub Pages, a
declaration in one module links to a type in another, and the previous
version's site remains reachable at its own path.

Gate evidence for `0.1.0`: protected-main run 47709639777 published the site,
GitHub Pages serves it at `https://nucleus-os.github.io/nucleus-sdk/`, whose
root redirects to `0.1.0/documentation/`, and `NucleusUI.Rect`'s declaration
links to `/documentation/nucleustypes/rect`, which loads.

## Phase 7 — Linux SDK

Status: active. Phase 1 of the [Linux application host plan](../platforms/linux/linux-app-host-plan.md),
which it follows, is complete.

The published package builds on Linux with the official swift.org Swift 6.4
toolchain and plain `swift build`, from the same package identity and
repository as macOS.

- **Slices.** Each platform's SDK is a slice its own role produces and tests
  without the other. Each slice supplies a resolved manifest section and the
  payload for its own platform. The macOS section names binary frameworks.
  Linux includes its Swift source closure and native binary dependencies.
  Verify each slice in its own role before joining them.
- **Manifest.** `sdk.release` joins the slices: one `Package.swift` whose
  `#if os(macOS)` and `#elseif os(Linux)` sections are the slices' sections,
  so each platform evaluates only its own targets and downloads only its own
  binary, and the joined sources, where a path two slices carry must hold the
  same bytes. Collider
  renders each section from its framework declarations: Linux system
  libraries as `.systemLibrary` targets and typed `.linkedLibrary` settings
  rather than private pkg-config files, and experimental features as
  `.enableExperimentalFeature`, so every Linux setting the SDK closure reads is
  one the SDK can carry. Package dependencies the closure reaches
  (`swift-collections`, `swift-system`) are pinned at the revisions the
  declarations name.
- **Native libraries.** `NucleusSkiaLinux.artifactbundle` is a SwiftPM
  static-library artifact bundle: one x86_64 `libNucleusSkia.a`, merged by
  `llvm-ar` from the archives the monorepo's Linux builds link, and
  one header tree the compiler discovers from the SDK's bridges. The bridges
  search Skia's checkout and dependencies, `src`, the vendored Vulkan headers,
  and Vulkan Memory Allocator, in the monorepo's Linux order; one list drives
  both the discovery pass and the bundle's `headerPaths`, so a consumer
  compiles the bridges against the directories their headers were found in.
  The tree carries the toolchain's `<swift/bridging>` as well, at its
  toolchain-relative path, because a stock Linux toolchain's clang does not
  search the toolchain's own `usr/include`. Each binary ships zipped as its
  own release asset, under a tag named by its own checksum, and the manifest
  declares it as a remote binary target, so the package repository holds only
  sources.
- **Products.** `Nucleus` and `NucleusFoundation` carry their Linux closure,
  with `LinuxHost` as the default host. Linux also exports
  `NucleusDesktop` and `NucleusSessionProtocol`. `NucleusGPU` on Linux
  carries math, GPU interfaces and profiling after system architecture
  Phase 9. Its Vulkan backend joins with
  Phase 2 of the [GPU plan](../graphics/nucleus-gpu-plan.md).
- **Consumer.** The consumer fixture builds on Linux too. Collider resolves it
  on the host against the Linux slice, then builds it offline in the Linux
  role's sandbox with the host's toolchain. It runs the GPU and foundation
  clients on both hosts and the desktop and session client on Linux.
- **Samples.** After each publication, `sdk-samples` builds every
  sample that declares Linux support directly on GitHub-hosted Ubuntu 26.04
  x86_64 runners, with the pinned official toolchain
  that `tools/install-swift-toolchain-linux.sh` installs. A sample's
  `platforms` file limits where it builds; `cutaway` is macOS-only until its
  renderer runs on the public GPU Vulkan backend. This limits the sample
  matrix only. Linux SDK qualification proceeds with the Linux consumer.

Gate: the consumer builds on Linux against its slice, and after the next
publication the Linux samples check passes against the published tag.
