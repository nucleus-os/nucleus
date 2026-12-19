# Swift SDK distribution

[Native frameworks](../frameworks/native-framework-architecture.md)
define the public interfaces and ABI. The generated SwiftPM package
delivers those products, their runtime dependencies and their documentation.

## Runtime compatibility

An application ships the Nucleus code resolved with its SDK. Upgrading
the desktop leaves independently installed applications on their own
versions. Application owners rebuild and redistribute to pick up fixes.
Keep Swift availability for actual host APIs. Query capabilities for
optional device features. Qualify the Wasm artifact against its own
loader, entry points and imports.

The [native API and ABI checks](../architecture/system-architecture-qualification.md#baseline-review)
and macOS executable swap still apply to binary Swift releases. Phase 3
of the [native Swift deployment plan](../collider/native-swift-deployment-plan.md)
replaces the Swift binary compatibility checks with rebuilds from consumer
source. Keep the public source review on both platforms.

## Invariant

Third-party applications consume Nucleus as a published SwiftPM package and
nothing else: no path into a checkout, no build-store location, no flags passed
on the command line.

- The published package is generated from one protected-main monorepo revision
  and is never edited by hand. Source changes are made only in the monorepo.
- It lives in its own repository, `nucleus-os/nucleus-sdk`. Each version is one
  commit on `main` and one semantic-version tag, annotated with the monorepo
  revision it was generated from. One platform's package is a commit beside
  `main` under a tag its digest names, which an application pins by revision.
- Its manifest declares only the public products. It carries no
  `unsafeFlags`, so SwiftPM accepts it as a version-pinned remote dependency.
- Since 0.8.0 macOS consumes verified XCFrameworks and Linux
  consumes sources plus native artifact bundles. Verify every downloaded
  asset by digest before making its version available.

### Web distribution

The [Web SDK gate](../platforms/web/nucleus-web-platform-plan.md#phase-6--deliver-the-web-sdk)
qualifies a separate browser archive for the same SwiftPM product.
The [preview builder](../../platforms/web/Package/README.md) evaluates
the root manifest with SwiftPM and checks the SDK requirement and lock
before selecting the precompiled browser closure. It implements a limited
manifest subset. SwiftPM still owns native resolution. A manifest runs
on the build machine, so host `#if os()` alone cannot select that
cross-build. [Test both destinations](../platforms/web/web-platform-qualification.md#external-browser-sdk)
with identical application sources on the same Linux host. Verify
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
- **Product scope.** Both platforms expose `Nucleus`, `NucleusFoundation`
  and `NucleusGPU`. Linux adds `NucleusDesktop` and `NucleusSessionProtocol`.
  Verify the [layout consumer](../frameworks/ui/native-layout-qualification.md#public-module-boundaries)
  through `Nucleus`. See the [source and ABI migration](../../sdk/package/README.md)
  for former standalone consumers.
  `NucleusNitroUI` and `NitroModules` join on both platforms through
  the [NitroUI SDK plan](../frameworks/nitro-ui/nitro-ui-sdk-plan.md).
  Add `Nucleus` for browser applications at [Web distribution](#web-distribution).
  Review additional products independently for that target.
- **Binary targets only in the generated manifest.** SwiftPM refuses to load a
  manifest whose local binary target is missing. Nucleus's own build has no
  manifest and links the native libraries Collider supplies; only the
  generated manifest declares binary targets.
- **Co-development.** A consumer's manifest names only the published URL. A
  developer changing Nucleus and a consumer together replaces that package
  with an unpacked local export through `swift package edit`, per-machine
  state outside the consumer's committed sources. An edited package answers
  no version requirement. A SwiftPM mirror does, so the exports Collider's
  own fixtures mirror, versioned `0.9999.<n>`, satisfy `from:` alone.

## macOS binary frameworks

Ship each framework as an XCFramework with its dynamic library and debug
symbols. Include public Swift interfaces for supported modules. Omit
interfaces for implementation dependencies. SwiftPM resolves remote
binary targets by URL and checksum. Clients compile against public
interfaces and embed the matching frameworks. Command-line clients
use `@executable_path` for the frameworks SwiftPM places beside them.

## Publication contract

Collider builds a complete package for each platform, `sdk.package.linux`
and `sdk.package.macos`. Protected main
[qualifies each alone](../collider/ci-architecture.md#release-qualification)
and [delivers](../collider/ci-architecture.md#delivery) each that qualified,
whatever became of the other platform. One version covers every platform. It is promoted from those
published packages and from nothing else, under the rules after these.

A version requires Linux x86_64 and macOS arm64, whatever CI can host on a
given day. Adding a target to that set is a product decision. Android and
the browser archive deliver through their own gates,
[Android qualification](../platforms/android/android-swift-java-qualification.md)
and [Web distribution](#web-distribution), each once its own packaging and
consumer requirements pass, and the browser archive keeps its requirement
on a native version.

- A platform's package is published in `nucleus-os/nucleus-sdk` under the
  annotated tag `platform/<target>/<package digest>`, where the digest is
  the SHA-256 of the package Collider exported and its qualification names.
  The tag's message names the target, the digest and the monorepo revision.
  The tag is no version: SwiftPM version resolution, `main`, the versioned
  documentation and the samples never see it.
- The tag points at a commit that holds the package tree alone. Its parent
  is the tip of `main`, which it never joins, so the commit leaves the
  package's workflow file as it found it. An application for that one
  platform pins the commit with `.package(url:, revision:)`. The package
  identity, products and imports are those of every version, and the
  manifest fails on any other platform with the one it supports. A pin
  never updates: the application returns to a version requirement once a version
  carries the change. The package's README says so.
- The same bytes are published once. The digest names the tag, so a retry,
  a rerun and a later revision that assembles an identical package find the
  tag, verify that it holds the same tree and its assets still resolve, and
  publish nothing. A tag never moves: one that holds another tree fails the
  publication.
- Each asset is downloaded through its public URL and checked before the
  tag is pushed. A publication interrupted before the tag leaves nothing a
  consumer can resolve, and the next one completes it.
- Deliveries take turns. The two targets share no tag and no asset, so one
  that fails leaves the other's package published.
- A fresh external application on the platform's own role pins the public
  commit, checks that its lockfile holds that revision and no version,
  builds and runs. Protected main records the publication and then the
  consumer's result in the product store, bound to the package digest and
  the qualification. `collider ci publication RELEASE REVISION` reads all
  three and fails while any is missing.

- The version's package is `sdk.release`: the platforms' packages joined
  under one manifest, with the documentation. Collider assembles it from
  the two package archives alone. Each platform's manifest section, tree
  and binaries are the ones its package holds, a download a package's
  record does not name fails the assembly, and so does a missing
  documentation site.
- A version is promoted only at a revision where each platform's package is
  qualified as the bytes the release joins, is public under its platform
  tag and ran in an external application on its own role. A suspended,
  failed or unpublished platform leaves the last version in place, and an
  earlier revision's evidence never fills the gap.
- Before the version advances, a fresh external application on Ubuntu and
  on macOS resolves the candidate package, with the public binaries its
  manifest names, builds and runs. The macOS job uses the product build's
  declared Xcode. A candidate that fails on either publishes nothing, and
  this is the version's only build: nothing builds it again once it is
  public.
- On macOS the candidate also holds binary compatibility with the version
  it follows. The GPU and Foundation executables are linked with the
  newest public version and then run, unchanged, beside the candidate's
  frameworks. A candidate that breaks them publishes nothing. Those two
  executables use only what the preceding version has, and the rest of
  the consumer exercises what a release adds. A change that deliberately
  breaks the interface they link names the newest public version as the
  last unrelated one, in the consumer fixture and in the same change. The
  version it becomes then has no predecessor, and the one after it is held
  to it.
- The tree is pushed to `nucleus-os/nucleus-sdk` as one commit on `main`
  and an annotated tag `0.N.P`. The commit replaces the whole tree, so a file
  or directory the package no longer carries leaves the repository with it
  and stays in the versions before. The tag's message names the monorepo
  revision and the release digest.
- The number says whether a version is safe to take. A release that breaks
  the version it follows becomes `0.N+1.0`, and any other `0.N.P+1`. The
  commit and the tag list each break. Applications require
  `.upToNextMinor(from:)`, which SwiftPM holds below the next break. Before 1.0
  a release may break anything, and its number always says so.
- Breaks are found, never declared. Each package carries in `abi/` the API and
  ABI `sdk.surface` measured of its own build. `collider ci changes` compares
  them with the newest public version's for every platform: a removed or
  changed declaration, a removed module and a platform no longer supported
  are breaks, and an addition is none. The publisher refuses a comparison
  made with any version but the newest. The comparison reads interfaces
  alone. It does not see a product removed from the manifest while its
  modules remain, a raised deployment target or a change in behavior.
- One release is one version. A tree identical to the latest version's
  publishes nothing: that version is the release's, and a retry, a rerun
  and a publication interrupted after its tag are reconciled with it. A
  release the store already records as published starts no publisher.
- A platform package's binaries share one GitHub pre-release, whose tag
  `binaries-<platform>-<digest>` names their checksums, so packages with the
  same binaries share it. Generated remote targets use its asset URLs and
  checksums. Local paths stay in snapshots. The pre-release exists before any
  version does, and the version's manifest is the one the candidate ran, so
  it downloads from there too.
- The version tag is pushed after each asset is downloaded through
  its public URL and its checksum matches, so no tag names an unreachable
  binary.
- A version has one GitHub release, under its tag: every platform's binaries
  and notes that list what it breaks and each monorepo commit since the
  version before that touched the SDK's sources or package files. The notes
  are the tag's message. Nothing resolves through this release, so it
  follows the tag, and a publication interrupted before it is completed by
  the next. Versions before this rule have none, and their manifests
  download from one release per binary, which must stay.
- Only a delivery publishes, and only the newest revision of `main` that
  qualified. Deliveries take turns and no push cancels one, so a version
  never goes back to an earlier tree. Dispatch the delivery workflow again
  to retry a failed publication: it reads from the records what is missing,
  and the publishers refuse a rerun of an old run. Publication runs in jobs
  separate from every one that builds or runs the package, so none of those
  holds the credential. The credential is a GitHub App installed only on
  `nucleus-os/nucleus-sdk` with contents write, whose token is minted per run
  from a private key available only through the main-only `nucleus-sdk`
  environment. The job receives the release as a run artifact, checked
  against the digest its qualification names, rather than building it. It
  does not depend on the Linux package release authority, version
  reservation, or signing identities, so the engine never waits on Linux
  product delivery.
- Protected main reads the version back. A fresh external application on
  Ubuntu selects the version from the public URL as any application does,
  which loads its manifest and downloads the Linux binaries it names
  against their checksums, and its lockfile must hold the version at the
  publisher's commit. Nothing is built.
- Protected main then records the promotion in the product store: the
  version and its commit, the release digest and its qualification, and
  each platform package the version joins with that package's own tag,
  commit and publication. The record is named by the version and written
  once, and the release's publication after it completes the release.
  `collider ci versions` lists every public version beside its promotion
  and fails when the two name different commits.
- A version records no consumer of its own. Each package it joins ran in
  an external application on its own role, and the joined package ran on
  both as the candidate. Nucleus CI requires no sample revision, checkout
  or credentials.
- A version pin and a platform pin are both permanent. A platform tag
  never moves and a version never moves, so an application that pins
  either resolves the same commit whatever is promoted later.
- Each version tag starts the public samples. The package carries a
  [Samples workflow](https://github.com/nucleus-os/nucleus-sdk/actions/workflows/samples.yml),
  `sdk/package/.github/workflows/samples.yml`, which calls the samples
  repository's [native workflow](https://github.com/nucleus-os/samples/actions/workflows/samples.yml)
  with the tag. The result stands in the SDK repository beside the
  version it judges, and the call needs no credential. The samples
  repository owns what a run builds and tests. Inspect a failed run in
  the SDK repository and rerun it independently of publication. Dispatch
  the workflow there with a version to check an older release.
- [Release discovery](https://github.com/nucleus-os/samples/actions/workflows/sdk-releases.yml)
  in the samples repository reconciles every hour. It requests a sample
  run for each version of the last 30 days that has none in either
  repository, so a tag whose run never started is still tested.
- The publisher's token cannot create or change a workflow. An owner
  pushes a change to the package's workflow to the SDK repository's
  `main` before the publication that carries it, and the generated tree
  then leaves the file as it found it. GitHub refuses a publication
  whose tree changes the file at the push to `main`, before any asset or
  tag.

Follow the [native qualification procedure](../collider/collider-build-qualification.md#native-sdk-delivery)
for staged and published consumers. Repeating the publisher job at
the same verified tip also checks the existing tag when the package is
unchanged. External browser builds consume the public samples directly.
Keep fault injection, recording comparisons and internal rendering
controls in the platform qualification suite.

## SDK documentation

Every published version carries a DocC site of the SDK's supported surface,
served from the SDK repository's GitHub Pages at
`https://nucleus-os.github.io/nucleus-sdk/<version>/documentation/`, with the
site root redirecting to the newest version.

- **Document each public declaration in its defining module.** A facade's
  symbol graph repeats re-exported symbols without their doc comments.
  Use its landing page and document modules reached through `@_exported`
  imports under their own names. NucleusUI defines and documents the layout values.
- **Docs are built the way a game sees the SDK.** The SDK builds cleanly only
  as a dependency, so `sdk.docs` builds a host package that
  depends on the supported macOS products from the local snapshot, with the compiler
  emitting public symbol graphs for every module. Nothing in the generated
  manifest changes: there is no documentation plugin dependency for games to
  inherit.
- **Links cross modules.** Modules convert in dependency order, each with its
  dependencies' archives, so a `NucleusUI` declaration naming `Rect` links to
  `NucleusGeometry`. `docc merge` combines them under a synthesized "Nucleus SDK"
  landing page, and DocC's static-hosting transform writes the site.
- **The site follows its key.** DocC sorts its JSON keys only when it
  pretty-prints, so the build sets `DOCC_JSON_PRETTYPRINT`. The site leaves
  out `link-hierarchy.json` and `linkable-entities.json`, which index one
  archive for linking from another and which DocC numbers in hash order.
  Two builds of one key write one site.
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
- **The package carries an agent skill.** `sdk/package/` holds the files the
  generated package carries at its root: its README, a hand-written
  `nucleus-sdk` skill for agents building on the SDK, and the Claude Code
  plugin manifests that make the SDK repository a marketplace. Each published
  version carries the skill matching its API, so a project pins both with
  `nucleus-os/nucleus-sdk#<version>`. The plugin has no version field: Claude Code
  identifies it by commit, and a stamped version would make every publication
  differ from the last. A generated API index joins the skill with the
  documentation pass that follows engine core Phase 3, when coverage makes it
  worth reading.

## Linux SDK

The published package builds on Linux with the official swift.org Swift 6.4
toolchain and plain `swift build`, from the same package identity and
repository as macOS.

- **Slices.** Each platform's SDK is a slice its own role produces and tests
  without the other. Each slice supplies a resolved manifest section and the
  payload for its own platform. The macOS section names binary frameworks.
  Linux includes its Swift source closure and native binary dependencies.
  A slice has two forms: its binary in place, which the role's consumer
  test resolves, and its binary as a checksummed download, which the
  release carries. Verify each slice in its own role before joining them:
  `sdk.release-check` evaluates the release form with the role's own
  SwiftPM and requires the slice to carry every path its targets declare
  and nothing beside them and its documentation.
- **Manifest.** `sdk.release` joins the slices: one `Package.swift` whose
  `#if os(macOS)` and `#elseif os(Linux)` sections are the slices' sections,
  so each platform evaluates only its own targets and downloads only its own
  binary, and the joined sources, where a path two slices carry must hold the
  same bytes. Collider
  renders each section from its framework declarations: Linux system
  libraries as `.systemLibrary` targets and typed `.linkedLibrary` settings
  rather than private pkg-config files, and experimental features as
  `.enableExperimentalFeature`, so every Linux setting the SDK closure reads is
  one the SDK can carry. Pin dependencies such as `swift-system` to the revisions the
  declarations name.
- **Native libraries.** `NucleusSkiaLinux.artifactbundle` is a SwiftPM
  static-library artifact bundle: one x86_64 `libNucleusSkia.a`, merged by
  `llvm-ar` from the archives the monorepo's Linux builds link, and
  one header tree the compiler discovers from the SDK's bridges. The bridges
  search Skia's checkout and dependencies, `src`, the vendored Vulkan headers,
  and Vulkan Memory Allocator, in the monorepo's Linux order; one list drives
  both the discovery pass and the bundle's `headerPaths`, so a consumer
  compiles the bridges against the directories their headers were found in.
  Skia's ICU headers sit at the top of the tree, where they include one
  another as `unicode/NAME`. The archive links that ICU, and the top comes
  ahead of any ICU a platform installs, so a consumer needs no ICU package
  and never compiles against one ICU while linking another. The macOS
  XCFramework's headers carry them the same way.
  The tree carries the toolchain's `<swift/bridging>` as well, at its
  toolchain-relative path, because a stock Linux toolchain's clang does not
  search the toolchain's own `usr/include`. Each binary ships zipped as a
  release asset beside the platform's others, and the manifest
  declares it as a remote binary target, so the package repository holds only
  sources. Collider writes the zip itself, so its bytes follow its contents,
  and the checksum in the manifest is the one SwiftPM computes. The release
  tree's `release.json` tells the publisher each asset's tag and checksum,
  the package's entries and the placeholder the site holds for its version.
- **Static linking.** SwiftPM compiles the SDK's sources into the
  application, so a program loads no Nucleus library.
  `--static-swift-stdlib` links the Swift runtime in as well. Swift keeps
  `libswiftCxx.a` and `libswiftCxxStdlib.a`, which C++ interoperability
  links, only in its dynamic library directory, so the build must name that
  directory. The [package README](../../sdk/package/README.md) gives the
  command. A macOS program loads the XCFrameworks and the system's runtime
  until the [source SDK](../collider/native-swift-deployment-plan.md#phase-3--deliver-swift-sources-on-both-native-platforms).
- **Products.** `Nucleus` and `NucleusFoundation` carry their Linux closure,
  with `LinuxHost` as the default host. Linux also exports
  `NucleusDesktop` and `NucleusSessionProtocol`. `NucleusGPU` on Linux
  carries math, GPU interfaces and profiling. Its Vulkan backend joins with
  Phase 2 of the [GPU plan](../graphics/nucleus-gpu-plan.md).
- **Consumer.** The consumer fixture builds on Linux too. Collider resolves it
  on the host against the Linux slice, then builds it offline in the Linux
  role's sandbox with the host's toolchain. It runs the GPU, foundation
  and layout clients on both hosts and the desktop and session client on Linux.
- **Samples.** The [native samples workflow](https://github.com/nucleus-os/samples/actions/workflows/samples.yml)
  builds each supported package with ordinary SwiftPM on Ubuntu and macOS.
  Repository changes exercise tracked pins. Release runs resolve the
  selected tag in a disposable checkout. Each sample's `platforms` file
  limits its supported hosts.
