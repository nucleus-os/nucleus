# Swift SDK distribution plan

Status: active. Phase 6 completes with the next published version, Phase 7
is in progress, and Phase 8 is deferred.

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
- Swift and first-party C++ bridge code ship as source and compile in the
  consumer's build. Native libraries (Skia and its dependencies) ship as binary
  targets downloaded by URL and checksum from the SDK repository's GitHub
  Release assets, one release per binary checksum: an XCFramework on macOS,
  static-library artifact bundles on Linux.

## Decisions

- **A generated repository, not the monorepo.** SwiftPM depends on source only
  through a git repository or a package registry. Depending on the monorepo
  would clone it with every submodule, expose the development manifest with its
  Linux, Android, compositor, and shell targets and their `unsafeFlags`, and put
  SDK versions in the monorepo's tag namespace.
- **Not a registry.** A registry dependency resolves only after each consumer
  configures the registry for its scope, and registries serve source archives
  only, so the native binaries need asset hosting regardless. GitHub hosts no
  Swift registry. If signed releases become a requirement, a self-hosted
  Forgejo or a managed Cloudsmith registry replaces the generated repository;
  only the publication step changes.
- **Source Swift, binary native code.** Binary Swift modules are excluded:
  library evolution with C++ interoperability and `package` access does not
  produce a usable interface.
- **Product scope.** `Nucleus` and `NucleusFoundation` on macOS first.
  `NucleusDesktop` and the Linux products join in Phase 7.
  `NucleusReactRuntime` and `NitroModules` join on both platforms through
  the [React Native SDK plan](react-native-sdk-plan.md).
- **No binary target in the development manifest.** SwiftPM refuses to load a
  manifest whose local binary target is missing. The development manifest keeps linking through the
  native SDK Collider supplies; only the generated manifest declares binary
  targets.
- **Co-development.** A consumer's manifest names only the published URL. A
  developer changing Nucleus and a consumer together points that URL at a local
  export with a SwiftPM mirror or `swift package edit`, both per-machine
  configuration outside the consumer's committed sources.

## Phase 1 — Express the public closure without unsafe flags

Status: complete. The macOS closure of `Nucleus` and `NucleusFoundation`
states Skia's definitions with `.define`, C++20 as the package's
`cxxLanguageStandard`, and Skia's headers as system header search paths, and
its diagnostics use typed warning settings. The `macos-arm64`, Linux, and
Android lanes pass in protected-main verification of `6b3a6d4b` and
`12f31781`.

The source of every target in the macOS closure of `Nucleus` and
`NucleusFoundation` builds from settings a generated manifest can state.

- Skia's compile definitions become `.define` settings, with `SK_METAL` on
  Apple platforms and `SK_VULKAN` elsewhere.
- C++20 becomes the package's `cxxLanguageStandard`. Swift, C, and C++
  diagnostics use SwiftPM's typed warning settings.
- Skia's headers reach the bridge targets through `.headerSearchPath` settings
  into `core/third-party/skia`, replacing the `-isystem` flags Collider passes.
- The only remaining unsafe settings in that closure are the Skia link
  libraries and their search path, which the generated manifest replaces with
  the binary target.

Gate: the `macos-arm64` lane and the Linux lanes pass on the changed manifest.

## Phase 2 — Export the macOS SDK

Status: complete. `sdk.export.macos-arm64` writes the merged
`libNucleusSkia.a`, `NucleusSkia.xcframework`, its zip and SwiftPM checksum,
and a `nucleus-sdk.git` snapshot into the build store, tagged with a version
derived from its contents.
`collider test sdk` passes.

A Collider task, `sdk.export.macos-arm64`, writes the SDK into the build store
from the macOS native SDK and the checkout.

- **XCFramework.** The render SDK's static archives merge into one archive
  (`libtool -static`) and become `NucleusSkia.xcframework` with the headers the
  bridges need: the transitive include closure of the bridge sources, taken
  from the compiler's dependency output. The task zips it and records the
  SwiftPM checksum.
- **Source tree.** The sources of every target in the products' closure are
  copied under the generated package's `Sources/`, with a generated
  `Package.swift` declaring those targets, the two products, and
  `NucleusSkia` as a binary target at the in-tree XCFramework path.
- **Repository snapshot.** The tree is committed to a bare git repository in
  the build store, so consumers resolve it exactly as they resolve the
  published repository. Its version is `0.9999.<n>`, with `n` taken from the
  commit's tree, written beside it as `version`. The minor is above every
  published version, so a `from:` requirement written against any published
  version accepts a local export, and the patch changes whenever the contents
  do, so SwiftPM never sees one version with two contents. After a new
  export, `swift package update` picks it up.

Gate: Collider host tests cover the closure computation and manifest
generation; `collider build sdk` produces the zip, checksum, and repository
snapshot.

## Phase 3 — Consume the export as a third party

Status: complete. `sdk.consumer.macos-arm64` resolves the consumer against
the snapshot through a SwiftPM mirror, builds it, and runs `EngineConsumer`;
that passes in protected-main verification. The user ran the consumer app on
the Mac and its window showed the producer's blue Metal 4 frame through
`ExternalImageView`.

`integration-tests/sdk-consumer` is a package whose manifest depends on
`https://github.com/nucleus-os/nucleus-sdk` by exact version, and nothing else
from Nucleus.

- The `macos-arm64` lane maps that URL to the Phase 2 snapshot with a SwiftPM
  mirror, so resolution applies SwiftPM's remote-dependency rules: no
  `unsafeFlags`, products only, no `package` declarations.
- Its app is an `App` whose window shows an `ExternalImageView` fed by a Metal
  4 producer on `metalDevice`. Its `EngineConsumer` executable loads the
  engine's shader library, which SwiftPM compiles from the SDK's Metal sources
  in the consumer's own build.

Gate: the lane resolves, builds, and tests the consumer against the export.
This replaces Phase 6 of the macOS Metal app host plan.

## Phase 4 — Move Homo Infinitus onto the SDK

Status: complete. SwiftPM resolved the game's exact SDK URL dependency through
a machine-local mirror to the exported `0.1.0` snapshot at
`8536fcd5e4f6e7c8e74e2b8ed43bdd78b526a812`. The game imports the public
`Nucleus` and `NucleusFoundation` products, and
`swift build --product Cutaway` with an isolated scratch directory linked
the arm64 executable. Interactive presentation remains in the game's
Cutaway qualification.

The game repository's manifest depends on the SDK by its published URL and
exact version. Until the first publication, its developer maps the URL to the
local export with a mirror. The Cutaway app shell (Phase 10 of the game's
Cutaway plan) builds on this dependency.

Gate: the game's `swift build` resolves Nucleus through the URL alone, with no
path in its committed sources.

## Phase 5 — Publish from protected main

Status: complete. Protected-main run 47703404228 verified `a8dce04b` and its
`publish-sdk` job published `nucleus-os/nucleus-sdk` `0.1.0` with the Skia
release `nucleus-skia-970d2a0ed873d177`. The release bundle is
`sdk.release`: the generated tree with a manifest naming Skia by URL and
checksum, the Skia archives, and `release.json`. `collider verify all`
builds it, documentation included, so a release that fails to assemble fails
the sweep; `collider package sdk --output` then copies it out of the build
store and `tools/publish-nucleus-sdk.py` publishes it. The publisher is the GitHub App
`nucleus-sdk-publish`, installed only on `nucleus-os/nucleus-sdk` with
contents write: its client ID is the repository variable
`NUCLEUS_SDK_PUBLISHER_CLIENT_ID`, whose absence skips assembly and
publication, and its private key is the `nucleus-sdk` environment's secret
`NUCLEUS_SDK_PUBLISHER_PRIVATE_KEY`. The repository's selected-actions
allowlist gained `actions/download-artifact` and
`actions/create-github-app-token` at the commits the workflow pins, a settings
change outside the tree. The consumer test resolves with its own SwiftPM
security and cache directories, because every local snapshot reuses one
version tag. Gate evidence: with SwiftPM configuration, security, and cache
directories of their own and no mirror, the consumer fixture resolved `0.1.0`
from GitHub, built, and `EngineConsumer` loaded 39 shader functions, and a
fresh clone of Homo Infinitus built every product and passed its 62 tests.

Protected-main CI publishes each verified revision whose generated tree
differs from the latest published version.

- The generated tree is pushed to `nucleus-os/nucleus-sdk` as one commit on
  `main` and an annotated tag `0.N.0` naming the monorepo revision, where `N`
  is one more than the highest published. Until 1.0 every release may break
  source compatibility. A tree identical to the latest version's publishes
  nothing.
- Skia is published once per XCFramework checksum, as the GitHub Release
  `nucleus-skia-<first 16 hex digits>` of the SDK repository, and every
  version built from the same Skia names that one asset. The published
  manifest's binary target names the asset URL and the Phase 2 checksum; the
  in-tree XCFramework path appears only in local snapshots.
- The version tag is pushed last, after the asset is downloaded through its
  public URL and its checksum matches, so no tag names an unreachable binary.
- Only the revision at main's tip publishes, whether a push or a dispatch
  verified it, so re-verifying a tip whose push run never finished publishes
  it and nothing behind the tip ever does. The publish job reads the tip after
  taking the serialized publication slot. Publication runs in a job separate
  from verification, so the verifying job never holds the credential. The credential is a GitHub App installed only on
  `nucleus-os/nucleus-sdk` with contents write, whose token is minted per run
  from a private key available only through the main-only `nucleus-sdk`
  environment. The job receives the verified bundle as a run artifact rather
  than building it. It does not depend on the Linux package release authority,
  version reservation, or signing identities, so the engine never waits on
  Linux product delivery.
- Every new version is built into every sample in `nucleus-os/samples`, after
  publication, on a stock GitHub-hosted Mac (`xcode-27`) that holds nothing of
  the verifying job's: `tools/check-samples.sh <version>` clones the samples,
  resolves each one's `nucleus-sdk` at that version with fresh SwiftPM state,
  builds it, and runs its tests. A change that breaks a sample fails the
  revision that made it. The samples pin the SDK through their committed
  `Package.resolved`; moving a pin is a samples commit, so the check only reads
  that repository.

Gate: on a machine with no Nucleus checkout and no mirror, the Phase 3 consumer
and Homo Infinitus resolve and build against the published tag.

## Phase 6 — Publish the SDK documentation

Status: active. `0.1.0`'s site is published; the remaining criterion, an older
version staying reachable, completes with the next published version.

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
  depends on all three products from the local snapshot, with the compiler
  emitting public symbol graphs for every module. Nothing in the generated
  manifest changes: there is no documentation plugin dependency for games to
  inherit.
- **Links cross modules.** Modules convert in dependency order, each with its
  dependencies' archives, so a `NucleusUI` declaration naming `Rect` links to
  `NucleusTypes`. `docc merge` combines them under a synthesized "Nucleus SDK"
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
  Phase 3 of the [engine core plan](nucleus-engine-core-plan.md).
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

Status: active. Phase 1 of the [Linux application host plan](linux-app-host-plan.md),
which it follows, is complete.

The published package builds on Linux with the official swift.org Swift 6.4
toolchain and plain `swift build`, from the same manifest and repository as
macOS.

- **Manifest.** The generated `Package.swift` carries each dependency's and
  setting's platform conditions from the root manifest, so one manifest serves
  both platforms. Every edge into a target states that target's whole platform
  set, the platforms some path from a product reaches it on, rather than only
  the edge's own condition: swift-build's SwiftPM backend before 6.4.4 flattens
  a product's transitive dependencies and keeps only the condition of the edge
  that first reaches each one (swiftlang/swift-package-manager `d06a0ccca`), so
  a single condition above the Linux host would let macOS build every Linux
  target beneath it. The closure fails if an edge's own condition disagrees
  with its dependency's platforms where its owner builds. Phase 8 makes Swift
  6.4.4 the floor and returns the closure to carrying each condition as
  written. The
  root manifest states its Linux system libraries as module-map `link`
  declarations and typed `.linkedLibrary` settings rather than private
  pkg-config files, and its experimental features as
  `.enableExperimentalFeature`, so every Linux setting the SDK closure reads is
  one the SDK can carry. Package dependencies the closure reaches
  (`swift-collections`, `swift-system`) are required `from:` the versions the
  monorepo resolves.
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
  search the toolchain's own `usr/include`. It ships
  zipped beside the XCFramework in one Skia release named by both archives'
  checksums.
- **Products.** `Nucleus` and `NucleusFoundation` carry their Linux closure,
  with `NucleusLinuxHost` as the default host. `NucleusEngine` on Linux
  carries engine math, GPU, and profiling; its Vulkan backend joins with
  Phase 6 of the [engine core plan](nucleus-engine-core-plan.md).
- **Consumer.** The consumer fixture builds on Linux too. Collider resolves it
  on the host against the exported snapshot, then builds it offline in the
  Linux role's sandbox with the host's toolchain and runs the engine client.
- **Samples.** After each publication, `check-samples-linux` builds every
  sample that declares Linux support directly on GitHub-hosted Ubuntu 26.04
  x86_64 runners, with the pinned official toolchain
  that `tools/install-swift-toolchain-linux.sh` installs. A sample's
  `platforms` file limits where it builds; `cutaway` is macOS-only until its
  renderer runs on the engine's Vulkan backend.

Gate: the consumer builds on Linux against the export, and after the next
publication the Linux samples check passes against the published tag.

## Phase 8 — Make Swift 6.4.4 the floor

Status: deferred until the `ubuntu-26.04` and `xcode-27` runner images carry
Swift 6.4.4.

Swift 6.4.4 carries swiftlang/swift-package-manager `d06a0ccca`, so the
swift-build backend applies every condition on the path to a product's
transitive dependency. When both runner images carry it:

- the generated SDK manifest declares `swift-tools-version: 6.4.4`, so an older
  toolchain fails with SwiftPM's minimum-version error instead of building
  Linux targets on macOS;
- `SDKSourceClosure` carries each dependency's condition as the root manifest
  writes it, and its per-edge condition pass, the invariant it enforces, and
  the Phase 7 paragraph describing them are deleted;
- the SwiftPM fork rebases onto the 6.4.4 release.

Gate: protected-main verification passes; the macOS sample check builds no
Linux target against the regenerated SDK; the Linux consumer and Linux sample
checks pass.
