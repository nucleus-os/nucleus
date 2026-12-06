# Swift SDK distribution plan

Status: active.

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
  `NucleusReactRuntime` joins when React Native runs on macOS (Phase 8 of the
  [macOS Metal app host plan](macos-metal-app-host-plan.md)). `NucleusDesktop`
  and the Linux products join in Phase 6.
- **No binary target in the development manifest.** SwiftPM refuses to load a
  manifest whose local binary target is missing, and the builder identity
  cannot write the checkout. The development manifest keeps linking through the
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
and a `nucleus-sdk.git` snapshot tagged `0.1.0` into the build store.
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
  the build store and tagged with the version the export was given, so
  consumers resolve it exactly as they resolve the published repository.

Gate: Collider host tests cover the closure computation and manifest
generation; `collider build sdk` produces the zip, checksum, and repository
snapshot.

## Phase 3 — Consume the export as a third party

Status: active. `sdk.consumer.macos-arm64` resolves the consumer against the
`0.1.0` snapshot through a SwiftPM mirror and builds its app, which presents a
Metal 4 frame through `ExternalImageView`; that build passes in protected-main
verification of `12f31781`. The standalone app's `--verify-presentation`
mode submits two backing-sized frames and checks the release event for the
first. The interactive check passes when the window shows the blue viewport
and prints `SDK presentation verified: backing pixel size and producer release`.
The run remains pending.

`integration-tests/sdk-consumer` is a package whose manifest depends on
`https://github.com/nucleus-os/nucleus-sdk` by exact version, and nothing else
from Nucleus.

- The `macos-arm64` lane maps that URL to the Phase 2 snapshot with a SwiftPM
  mirror, so resolution applies SwiftPM's remote-dependency rules: no
  `unsafeFlags`, products only, no `package` declarations.
- Its app is an `App` whose window shows an `ExternalImageView` fed by a Metal
  4 producer on `metalDevice`. Its test target presents a producer frame and
  checks the view's pixel size and the frame's release.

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

Status: active. `sdk.release.macos-arm64` assembles the release bundle: the
generated tree with a manifest naming Skia by URL and checksum, the
XCFramework zip, and `release.json`. `collider package macos-sdk --output`
copies it out of the build store. After every protected-main verification, the
verify job hands the bundle to a `publish-sdk` job on a GitHub-hosted runner,
which `tools/publish-nucleus-sdk.py` drives. Host tests cover the bundle, and
a local bare repository exercised the publisher's first, unchanged, changed,
and mismatched-checksum runs. `nucleus-os/nucleus-sdk` exists empty, and the
`nucleus-sdk` environment admits only `main`. The publisher is the GitHub App
`nucleus-sdk-publish`, installed only on `nucleus-os/nucleus-sdk` with
contents write: its client ID is the repository variable
`NUCLEUS_SDK_PUBLISHER_CLIENT_ID`, whose absence skips assembly and
publication, and its private key is the `nucleus-sdk` environment's secret
`NUCLEUS_SDK_PUBLISHER_PRIVATE_KEY`. The repository's selected-actions
allowlist gained `actions/download-artifact` and
`actions/create-github-app-token` at the commits the workflow pins, a settings
change outside the tree; pinning them first produced a jobless
`startup_failure`. The consumer test resolves with its own SwiftPM security
and cache directories, because every local snapshot reuses one version tag
that the account's fingerprint store would otherwise reject. The first
publication is pending.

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
  from verification, on a GitHub-hosted runner, so the builder never holds the
  credential. The credential is a GitHub App installed only on
  `nucleus-os/nucleus-sdk` with contents write, whose token is minted per run
  from a private key available only through the main-only `nucleus-sdk`
  environment. The job receives the verified bundle as a run artifact rather
  than building it. It does not depend on the Linux package release authority,
  version reservation, or signing identities, so the engine never waits on
  Linux product delivery.

Gate: on a machine with no Nucleus checkout and no mirror, the Phase 3 consumer
and Homo Infinitus resolve and build against the published tag.

## Phase 6 — Linux SDK

Status: deferred until the engine's Vulkan backend builds a Linux consumer.

The export gains `linux-arm64` and `linux-x86_64`: the render SDK's archives
as static-library artifact bundles, `NucleusDesktop` as a product, and Linux
sources in the generated tree. The Phase 3 consumer gains a Linux build on the
container lanes.

Gate: the consumer builds on both Linux architectures against the export and,
after the next publication, against the published tag.
