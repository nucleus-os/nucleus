# Swift SDK distribution

[Native frameworks](../frameworks/native-framework-architecture.md)
define the public interfaces and ABI. The generated SwiftPM package
delivers those products, their runtime dependencies and their documentation.

## Runtime compatibility

An application ships the Bitmeadow code resolved with its SDK. Upgrading
the desktop leaves independently installed applications on their own
versions. Application owners rebuild and redistribute to pick up fixes.
Keep Swift availability for actual host APIs. Query capabilities for
optional device features. Qualify the Wasm artifact against its own
loader, entry points and imports.

The [native API and ABI checks](../architecture/system-architecture-qualification.md#baseline-review)
still apply: they read what a version breaks for source clients. The
[prebuilt SDK plan](prebuilt-swift-sdk-plan.md) ships one static archive
per platform. Keep the public API review on every platform.

## Invariant

Third-party applications consume Bitmeadow as a published SwiftPM package and
nothing else: no path into a checkout, no build-store location, no flags passed
on the command line.

- The published package is generated from one protected-main monorepo revision
  and is never edited by hand. Source changes are made only in the monorepo.
- It lives in its own repository, `bitmeadowhq/bitmeadow-sdk`. Each version is one
  commit on `main` and one semantic-version tag, annotated with the monorepo
  revision it was generated from, and has one GitHub release that carries
  every platform's downloads.
- Its manifest declares only the public products. It carries no
  `unsafeFlags`, so SwiftPM accepts it as a version-pinned remote dependency.
- Each platform consumes one verified static XCFramework and compiles none of
  Bitmeadow. Verify every downloaded
  asset by digest before making its version available.

### Web distribution

The [Web SDK gate](../platforms/web/bitmeadow-web-platform-plan.md#phase-6--deliver-the-web-sdk)
qualifies a separate browser archive for the same SwiftPM product.
`sdk.package.web` gives the release `BitmeadowWeb.json` at the package root
and `BitmeadowWeb-wasm32.tar.gz` as a download. The descriptor binds the name and SHA-256 of the archive.
The CLI reads it at the Git revision selected by SwiftPM and verifies
a private copy before extraction. A change to the consumer lock does
not rebuild the Web SDK. Public delivery remains gated on browser checks.
The [Web builder](../../platforms/web/Package/README.md) evaluates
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

The [Web archive](../platforms/web/web-platform-qualification.md#threaded-sdk-delivery)
has one descriptor, one pthread runtime and one application build.
Verify worker assets with the loader
and Wasm. Require the [hosting contract](../platforms/web/bitmeadow-web-platform-plan.md#web-deployment)
in package instructions, staged consumers and deployment examples.

## Decisions

- **A generated repository, not the monorepo.** SwiftPM depends on source only
  through a git repository or a package registry. A manifest at the
  monorepo's root would check out every submodule, 1.2 GB for each
  application, and would have to hold the checksums of binaries not yet built
  from its commit. A generated commit under a tag of the monorepo avoids both:
  SwiftPM resolved a trial of one and checked out 200 KB. It still
  makes each application clone the monorepo's whole history, 39 MB against
  15 MB at 0.0.1 and growing with every commit, puts SDK versions among the
  monorepo's tags and releases, and fixes a URL that applications cannot
  leave. One repository and one credential fewer do not repay that, since a
  delivery maintains the generated repository alone.
- **Not a registry.** A registry dependency resolves only after each consumer
  configures the registry for its scope, and registries serve source archives
  only, so the native binaries need asset hosting regardless. GitHub hosts no
  Swift registry. If signed releases become a requirement, a self-hosted
  Forgejo or a managed Cloudsmith registry replaces the generated repository;
  only the publication step changes.
- **Product scope.** Both platforms expose `Bitmeadow`, `BitmeadowFoundation`,
  `BitmeadowGPU` and `BitmeadowGPUView`. Linux adds `BitmeadowDesktop` and
  `BitmeadowSessionProtocol`.
  Verify the [layout consumer](../frameworks/ui/native-layout-qualification.md#public-module-boundaries)
  through `Bitmeadow`. See the [source and ABI migration](../../sdk/package/README.md)
  for former standalone consumers.
  `BitmeadowNitroUI` and `NitroModules` join on both platforms through
  the [NitroUI SDK plan](../frameworks/nitro-ui/nitro-ui-sdk-plan.md).
  Add `Bitmeadow` for browser applications at [Web distribution](#web-distribution).
  Review additional products independently for that target.
- **Binary targets only in the generated manifest.** SwiftPM refuses to load a
  manifest whose local binary target is missing. Bitmeadow's own build has no
  manifest and links the native libraries Collider supplies; only the
  generated manifest declares binary targets.
- **Co-development.** A consumer's manifest names only the published URL. A
  developer changing Bitmeadow and a consumer together replaces that package
  with an unpacked local export through `swift package edit`, per-machine
  state outside the consumer's committed sources. An edited package answers
  no version requirement. A SwiftPM mirror does, so the exports Collider's
  own fixtures mirror, versioned `0.9999.<n>`, satisfy `from:` alone.

## macOS SDK

`BitmeadowMacOS.xcframework` holds the public modules' textual interfaces and
one arm64 static library: every module's `sdk` objects and the Skia
objects they can reach, with debug information. Each product lists it and
`BitmeadowLink`, a source target whose linker settings name the system
libraries and frameworks Bitmeadow and Skia call. They come from the module
declarations. An application needs no setting of its own, loads only the
system's libraries, and has no framework to embed or sign.

The [private names](#linux-sdk) of the Linux archive apply here too. Xcode
has no tool that renames a symbol in an object, so Collider rewrites each
object's symbol table itself. The slice links the whole archive once with no
symbol left undefined.

Archive the dSYM of a release build: Xcode writes one, and `dsymutil` makes
one from a SwiftPM build on the machine that linked it. It names Bitmeadow's
files and lines in a crash report of the stripped program.

## Publication contract

Exactly one GitHub release carries a version, and all its platforms come
from one revision. Protected main
[qualifies](../collider/ci-architecture.md#release-qualification) each
platform's package on its own. Someone decides when a revision becomes a
version and [starts its delivery](../collider/ci-architecture.md#delivery).
Permanent publication of unmerged work uses a [preview](#previews), which
is no version in this contract's sense. The
[development build contract](#development-builds) covers temporary
consumption of CI results outside publication.

### Development builds

The verification workflow exposes an index for 14 days after joining
tested platform packages. The CLI checks the GitHub attempt and artifact
digest. On main it also verifies the signed verdict and product manifest.
A PR package may come from that run's handoff. Its code is untrusted.
The CLI needs GitHub Actions read access for artifact downloads.
Set `GH_TOKEN` or `GITHUB_TOKEN` for the invocation. The CLI removes
these variables before executing package code.

Use `--sdk main`, a commit SHA, `pr:NUMBER`, `run:ID/ATTEMPT` or
`file:PATH` with `bitmeadow doctor`, `build` or `run`. A PR requires
`--trust-sdk run:ID/ATTEMPT` and a local archive requires
`--trust-sdk sha256:DIGEST`. Review these inputs before executing them.
`bitmeadow sdk use SELECTOR` stores an immutable selection outside the
checkout. `bitmeadow sdk status --json` reports the SwiftPM pin, selected
attempt and cached platforms. `bitmeadow sdk reset` clears this worktree.
CI ignores local preferences. An explicit selection takes priority.

Desktop staging supports one SwiftPM manifest with a direct dependency
on the public SDK and files inside the package root. Keep external local
dependencies, symlinks and versioned manifests out of the staged package.
Use the original lockfile on Android and Web. A Web override needs a
builder that verifies candidate archives. Missing evidence fails the build.

The private SwiftPM package evaluates the original dependency declarations
and replaces only the direct SDK dependency. It mounts checked binary ZIPs
by local path. SwiftPM's remote download lock includes the full cache
path and URL and can exceed the Windows path limit. The regular joined
consumer still exercises download URLs and checksums. A candidate cannot
change unrelated pins. Keep scratch directories, archives and preferences
separate from the published SDK. A saved selection can reuse a verified
archive offline. A new download needs current evidence.

Resolve a moving selector once. A PR selector must match the current
head, base and tested merge. Check both merge parents when reopening a
retained run, including after branch deletion. A later attempt supersedes
the old one. An unavailable platform stays unavailable. The index carries
no authority to publish, promote or deploy anything.

#### Candidate qualification

`sdk.resolution` exercises the original exact requirement on every joined
release. Run `TestCandidateSwitch` in `collider/internal/fixture` with
`BITMEADOW_SDK_RELEASE` set: the offline range fixture switches between a tag
and two candidates, uses a candidate-only API, and checks the linked result
and unrelated pin. Run the resolver's race tests for concurrent cache use,
offline restart, corrupt archives, changed PRs and project isolation.

In [samples](https://github.com/bitmeadowhq/samples/actions/workflows/candidates.yml)
use the published CLI. Pass the same exact run and candidate ID to every
build. Exercise the retained PR and a protected main separately. Check
the manifest and lockfile before selection and after resetting and
rebuilding the release. Report unavailable displays, interaction and
capture separately. Keep this manual workflow independent of Pages.

[PR 12](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51681488200)
proved partial availability. Linux built, Android was refused and the
tested merge remained usable after branch deletion. CLI v0.0.6 built all
six samples against [protected main](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51691661622)
in the [five-platform and Proton matrix](https://github.com/bitmeadowhq/samples/actions/runs/51694222167).
Local checks captured all six on Vulkan through Proton and
verified Web texture readback and a control transition per application.
These checks establish neither physical presentation nor browser
composition. Headless Chrome returned a transparent Counter screenshot
with shared-image SkSurface errors despite a passing WebGPU readback.
Compare the browser screenshot with the same known pixels when changing
the headless browser configuration.

### Published versions

A version covers every platform unless its delivery is told to leave one
out, which is for a platform no machine was there to test. Its release
record and notes name the platform, why, and the newest version that carries
it. On a Mac, SwiftPM stops at a version without macOS and names that
version. The Bitmeadow CLI refuses Android or Web at a version without its
descriptor. A published version never changes, so a
later version adds the platform, which may be the same revision with that
platform's package joined. Linux is in every version, because the CLI
installs the Android and Web SDKs there and the documentation is rendered
there.

Starting with [0.0.2](https://github.com/bitmeadowhq/bitmeadow-sdk/releases/tag/0.0.2),
the platforms are Linux x86_64, macOS arm64, [Android arm64](android-sdk-and-samples-plan.md)
and [Web](#web-distribution).
[0.0.3](https://github.com/bitmeadowhq/bitmeadow-sdk/releases/tag/0.0.3) adds Windows x86_64.
Versions through 0.0.14 can draw there with Direct3D 12 through Dawn as well
as Vulkan. Later ones draw with Vulkan alone, and their `BitmeadowGPU` on
Windows is `VulkanDevice` in place of `D3D12Device`. A platform whose checks fail holds
back every version of that revision. One SwiftPM selection pins every download.

Android host qualification covers two in-tree applications. The
[external build gate](android-sdk-and-samples-plan.md#phase-2--prove-an-isolated-android-sdk-build)
also requires a matched native SDK, host AAR and build integration.
Test the package with an isolated consumer before it qualifies and the
published set from the samples repository afterward. Preserve the
macOS and Linux release requirements while Android qualifies separately.

The [Android distribution candidate](../../collider/internal/android/bundle.go)
has two outputs. The SDK commit carries `BitmeadowAndroid.json` at its root.
The corresponding release carries `BitmeadowAndroid-arm64-v8a.zip`. Its
single `BitmeadowAndroid-arm64-v8a/` directory contains `android-sdk.json`,
`bitmeadow.aar` and the `arm64-v8a/` tree with the native SDK, Gradle
integration, default activity and notices. The manifest also covers
`arm64-v8a/tools.json`, the Linux tool URLs, SHA-256 digests, installation
paths and generated Android package metadata selected for that SDK.
Gradle verification metadata pins the Maven repository. The descriptor names the
asset in `asset`, its SHA-256 in `sha256` and the manifest SHA-256 in
`manifestSHA256`. Both digests use lowercase hexadecimal.

SwiftPM supplies the version and commit. Neither belongs inside the ZIP
or descriptor. The installer reads the descriptor from that exact Git
object. It verifies the ZIP before extraction, then the manifest, the
complete native file set and the AAR before making the version visible.
The local installation receipt and Beacon's synthetic pin stay outside
the release. [`sdk.package.android`](../../collider/internal/androidrelease/candidate.go)
holds both outputs. The Android ZIP has no
SwiftPM binary target. The publisher checks the SDK descriptor against
the asset checksum and the inner manifest, then uploads and verifies the
ZIP like every other download. Once the latest public tag
carries a platform, publication refuses a release that drops it without
naming it as left out.

- The release is `sdk.release`: each platform's tested package joined
  under one manifest, with the documentation. Collider assembles it from
  the package archives alone. Each platform's manifest section, tree
  and binaries are the ones its package holds, a download a package's
  record does not name fails the assembly, and so does a missing
  documentation site. A delivery assembles it from the qualified packages.
- Each platform's package passed
  [its own checks](../collider/ci-architecture.md#package-qualification)
  before it qualified. Applications are tried in the samples, and no
  delivery waits for them. Before
  anything is public, an empty package on Linux resolves the
  joined one, with the release's own binaries
  in SwiftPM's download cache. A release that does not resolve publishes
  nothing.
- The tree is pushed to `bitmeadowhq/bitmeadow-sdk` as one commit on `main`
  and an annotated tag `0.N.P`. The commit replaces the whole tree, so a file
  or directory the package no longer carries leaves the repository with it
  and stays in the versions before. The tag's message names the monorepo
  revision and the release digest.
- Every release before 0.1 is `0.0.P+1` and may break anything, so
  applications require `exact:`. When 0.1 starts is a product decision, made
  in the publisher. From then on the number says whether a version is safe to
  take: a release that breaks the version it follows becomes `0.N+1.0`, and
  any other `0.N.P+1`. Applications then require `.upToNextMinor(from:)`,
  which SwiftPM holds below the next break. The commit and the tag list each
  break of every version.
- Breaks are found, never declared. Each package carries in `abi/` the API and
  ABI `sdk.surface` measured of its own build. `collider ci changes` compares
  them for every platform with the newest public version that carries it,
  which is an earlier one after a version that left the platform out: a
  removed or changed declaration and a removed module are breaks, and an
  addition is none. Leaving out a platform the newest version carries is a
  break too, so from 0.1 on it takes a new minor version. The publisher
  refuses a comparison made with any version but the newest. The comparison reads interfaces
  alone. It does not see a product removed from the manifest while its
  modules remain, a raised deployment target or a change in behavior.
- One release is one version. A tree identical to the latest version's
  publishes nothing: that version is the release's, and a retry, a rerun
  and a publication interrupted after its tag are reconciled with it. A
  release the store already records as published starts no publisher.
- A version has one GitHub release, under its tag: its platforms' binaries
  and notes that list the platforms it carries, adds and leaves out, what it
  breaks and each monorepo commit since the
  version before that touched the SDK's sources or package files. The notes
  are the tag's message. Generated remote targets download from that release
  by checksum. Local paths stay in snapshots.
- The number is known only to the publisher, so the joined manifest
  holds `BITMEADOW-SDK-VERSION` in each download's address and the publisher
  fills it in. A manifest that does not hold it once for each binary fails
  the publication. The addresses are all the publication changes of what was
  tested.
- Nothing is public until everything is in place. The publisher uploads the
  binaries to a draft release, which no one else sees, then pushes the
  commit and the tag as one atomic update, then publishes the draft and
  checks every download through its public URL. A publication that stops
  before the push leaves a draft, which the next replaces. One that stops
  after it leaves a tag whose draft is whole, which the next publishes.
- An application downloads a version's binaries anew even when they equal
  the last version's, because the address names the version.
- Numbering starts at 0.0.1. The 40 versions published before it, through
  0.40.0, were deleted with their tags, downloads and documentation. A
  version above 0.0.1 that another document records as evidence is one of
  those unless it was published later. Their promotions, from 0.29.0, stay
  in the product store. A promotion exists once for a number, so delete the
  old ones before the numbering reaches 0.29.0 again.
- The owner replaced 0.0.1 once, on 2026-12-20, with the first prebuilt SDK,
  and began the SDK repository's history again at that commit. The first
  0.0.1, at `c2f0ec6b8979` from bitmeadowhq/bitmeadow@bd07ed6ec24a, is in no
  branch and its promotion is deleted. SwiftPM refuses the new one where it
  recorded the first: delete `bitmeadow-sdk-*.json` from its
  `security/fingerprints` directory and resolve again. This is no
  procedure: a version still never moves.
- Protected pushes sign tested candidates. Explicit
  [qualification](../collider/ci-architecture.md#release-qualification)
  verifies the selected digest against the original gates and stored
  products and obtains missing independent comparisons. A tested
  candidate permits assembly rehearsal and cannot authorize delivery.
- Only a delivery publishes, and only the newest revision of `main` that
  qualified every platform the version carries. Deliveries take turns and no push cancels one, so a version
  never goes back to an earlier tree. Dispatch the delivery workflow again
  to retry a failed publication: it reads from the records what is missing,
  and the publisher refuses a rerun of an old run. Publication runs in a job
  separate from every one that builds or runs the package, so none of those
  holds the credential. The credential is a GitHub App installed only on
  `bitmeadowhq/bitmeadow-sdk` with contents write, whose token is minted per run
  from a private key available only through the main-only `bitmeadow-sdk`
  environment. The job receives the release as a run artifact, checked
  against the digest its assembly printed, rather than building it. It
  does not depend on the Linux package release authority, version
  reservation, or signing identities, so the engine never waits on Linux
  product delivery.
- Protected main reads the version back. A disposable SwiftPM manifest on
  Ubuntu selects the version from the public URL as any application does,
  which loads its manifest and downloads the Linux binaries it names
  against their checksums, and its lockfile must hold the version at the
  publisher's commit. Nothing is built.
- Protected main then records the promotion in the product store: the
  version and its commit, the release digest, each platform's package with
  its qualification, and what the version leaves out. The
  record is named by the version and written
  once, and completes the release.
  `collider ci versions` lists every public version beside its promotion
  and fails when the two name different commits. Last, the monorepo revision
  receives the tag `sdk-<version>`.
- Bitmeadow CI requires no sample revision, checkout or credentials.
- A version never moves.
- Each version tag starts the public samples. The package carries a
  [Samples workflow](https://github.com/bitmeadowhq/bitmeadow-sdk/actions/workflows/samples.yml),
  `sdk/package/.github/workflows/samples.yml`, which verifies the tagged
  package's release inventory and every download against the checksums
  in its manifest and descriptors. Independently it calls the samples
  repository's [native workflow](https://github.com/bitmeadowhq/samples/actions/workflows/samples.yml)
  with the tag. The result stands in the SDK repository beside the
  version it judges, and the call needs no credential. The samples
  repository checks exact pins, installs the published CLI, builds and
  tests applications, and verifies deployed Web assets on its own main
  branch. Inspect a failed run in
  the SDK repository and rerun it independently of publication. Dispatch
  the workflow there with a version to check an older release.
- [Release discovery](https://github.com/bitmeadowhq/samples/actions/workflows/sdk-releases.yml)
  in the samples repository reconciles every hour. It requests a sample
  run for each version of the last 30 days that has none in either
  repository, so a tag whose run never started is still tested.
- The publisher's token cannot create or change a workflow. An owner
  pushes a change to the package's workflow to the SDK repository's
  `main` before the publication that carries it, and the generated tree
  then leaves the file as it found it. GitHub refuses a publication
  whose tree changes the file at the push, so neither the commit nor the
  tag appears.

Follow the [native qualification procedure](../collider/collider-build-qualification.md#native-sdk-delivery)
for staged and published consumers. Repeating the publisher job at
the same verified tip also checks the existing tag when the package is
unchanged. External browser builds consume the public samples directly.
Keep fault injection, recording comparisons and internal rendering
controls in the platform qualification suite.

### Previews

A preview shares a pull request's SDK before it merges.
[Publishing one](../collider/ci-architecture.md#previews) is always someone's
decision and names the pull request.

- Its version is the next one that may break the API, the branch's name and a
  count, such as `0.0.4-gestures.1`. Each name counts alone, and a tree its
  newest preview already exposes publishes none.
- An application gets one only by naming it, as in
  `exact: "0.0.4-gestures.1"`. SwiftPM leaves previews out of a range such as
  `from: "0.0.3"`.
- It is a tag and a GitHub pre-release of the SDK repository. It moves
  neither that repository's `main`, nor the latest release, nor the
  documentation, and numbering ignores it: 0.0.4 follows 0.0.3 whether or not
  it had previews.
- Its notes say it is unmerged and name the pull request. It has no
  promotion, and `collider ci versions` does not list it.
- It is as public and as permanent as a version. It is never moved or
  deleted, so an application that pinned one keeps building.
- Its tag matches the package's Samples workflow, so the public samples run
  against it too. Nothing waits for that run.

## SDK documentation

Every published version carries a DocC site of the SDK's supported surface,
served from the SDK repository's GitHub Pages at
`https://bitmeadowhq.github.io/bitmeadow-sdk/<version>/documentation/`, with the
site root redirecting to the newest version.

- **Document each public declaration in its defining module.** A facade's
  symbol graph repeats re-exported symbols without their doc comments.
  Use its landing page and document modules reached through `@_exported`
  imports under their own names. BitmeadowUI defines and documents the layout values.
- **Docs are built the way a game sees the SDK.** Each platform's
  `sdk.symbols` task reads the public interfaces that platform's clients
  compile against, with the doc comments the compiler wrote beside each
  module, and extracts a symbol graph for every documented module. It
  compiles nothing. The platform's package carries the result beside the
  tree it publishes, and a version leaves it out.
- **The site covers the platforms it is given.** `sdk.docs` renders on
  Linux from the packages' symbols, so it needs no Mac. DocC gives a
  declaration several platforms share one page that names them, and a module
  only one platform has, such as `GPUMetal` or `GPUVulkan`, its own.
- **Links cross modules.** Modules convert in dependency order, each with its
  dependencies' archives, so a `BitmeadowUI` declaration naming `Rect` links to
  `BitmeadowGeometry`. `docc merge` combines them under a synthesized "Bitmeadow SDK"
  landing page, and DocC's static-hosting transform writes the site.
- **The site follows its key.** DocC sorts its JSON keys only when it
  pretty-prints, so the build sets `DOCC_JSON_PRETTYPRINT`. The site leaves
  out `link-hierarchy.json` and `linkable-entities.json`, which index one
  archive for linking from another and which DocC numbers in hash order.
  Two builds of one key write one site.
- **Only the publisher knows the version.** The site is built with the base
  path `bitmeadow-sdk/BITMEADOW-SDK-VERSION`. The docs action fails if that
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
  monorepo carries its articles and overview into the site. Every extraction
  logs each module's documented and total public symbols, leaving out
  compiler-synthesized members; coverage is reported, never a gate. New or
  changed public API is documented in the same change, and a dedicated pass
  over the engine and app basics, with a getting-started article, follows
  the first downstream scene integration after the [GPU split](../architecture/system-architecture-qualification.md#gpu-product-and-viewport).
- **The package carries an agent skill.** `sdk/package/` holds the files the
  generated package carries at its root: its README, a hand-written
  `bitmeadow-sdk` skill for agents building on the SDK, and the Claude Code
  plugin manifests that make the SDK repository a marketplace. Each published
  version carries the skill matching its API, so a project pins both with
  `bitmeadowhq/bitmeadow-sdk#<version>`. The plugin has no version field: Claude Code
  identifies it by commit, and a stamped version would make every publication
  differ from the last. A generated API index joins the skill with the
  documentation pass that follows engine core Phase 3, when coverage makes it
  worth reading.

## Linux SDK

The published package builds on Linux with the official swift.org Swift 6.4.4
toolchain and plain `swift build`, from the same package identity and
repository as macOS.

- **Slices.** Each platform's SDK is a slice its own role produces and tests
  without the other. Each slice supplies a resolved manifest section and the
  payload for its own platform. Each section names its archive, and
  the Linux one the Slang compiler too.
  A slice has two forms: its binary in place, which the role's consumer
  test resolves, and its binary as a checksummed download, which the
  release carries. Verify each slice in its own role before joining them:
  `sdk.release-check` evaluates the release form with the role's own
  SwiftPM and requires the slice to carry every path its targets declare
  and nothing beside them and its documentation.
- **Manifest.** `sdk.release` joins the slices: one `Package.swift` whose
  `#if os(macOS)`, `#elseif os(Linux)` and `#elseif os(Windows)` sections
  are the slices’ sections,
  so each platform evaluates only its own targets and downloads only its own
  binary, and the joined sources, where a path two slices carry must hold the
  same bytes. Each Linux and Windows product lists the archive and `BitmeadowLink`, a source
  target that imports the Swift modules whose libraries the archive needs.
  The SDK has no package dependencies.
- **Archive.** `BitmeadowLinux.xcframework` holds the public modules' textual
  interfaces and one x86_64 static library. The declared library is an empty
  archive, because SwiftPM unpacks it into every static library a client's
  package builds. Its `DebugSymbolsPath` directory, whose contents Swift Build
  copies beside the library, holds a linker script, which `BitmeadowLink` links,
  and what the script names:
  - the archive of every module's `sdk` objects and the Skia objects they can
    reach, with debug information, so a crash trace names Bitmeadow files;
  - the toolchain's two C++ interoperability libraries, which a static
    runtime's search path lacks;
  - a stub for each system library, which exports under the library's soname
    only the symbols the archive uses. An application needs no
    development package, and loads only the libraries it reaches.

  The slice links the whole archive once with no symbol left undefined, so a
  missing stub or object fails its build.
- **Private names.** An application can link its own `swift-system` or libpng,
  implement a Wayland protocol itself, or name a module `Renderer`. The `sdk`
  configuration compiles every module outside the public frameworks under an
  ABI name of Bitmeadow's own, and the archive prefixes every C symbol that is
  not already Bitmeadow's. C++ symbols keep their names.
- **Processor.** Every program that links the archive checks for x86-64-v3
  before its initializers run, and otherwise names the requirement and exits.
  The loader's own refusal depends on a mark that LLD drops.
- **Downloads.** Each binary ships zipped as a
  release asset beside the platform's others, and the manifest
  declares it as a remote binary target, so the package repository holds only
  sources. Collider writes the zip itself, so its bytes follow its contents,
  and the checksum in the manifest is the one SwiftPM computes. The release
  tree's `release.json` tells the publisher each asset's checksum,
  the package's entries and the placeholder the manifest and the site hold
  for the version.
- **Static linking.** A Linux program loads no Bitmeadow library.
  `--static-swift-stdlib` links the Swift runtime in as well. It requires LLD,
  because the default linker leaves the static Foundation's symbols
  undefined. The [package README](../../sdk/package/README.md) gives the
  command. A macOS program loads the system's Swift runtime.
- **Products.** `Bitmeadow` and `BitmeadowFoundation` carry their Linux closure,
  with `LinuxHost` as the default host. Linux also exports
  `BitmeadowDesktop` and `BitmeadowSessionProtocol`. `BitmeadowGPU` on Linux
  carries math, GPU interfaces and profiling. Its Vulkan backend joins with
  Phase 2 of the [GPU plan](../graphics/bitmeadow-gpu-plan.md).
- **Applications.** An application builds with the stock toolchain and
  needs no development package of a library the SDK uses. On Linux a
  release build holds the Swift runtime. On macOS a release program loads
  only the system's libraries. Collider builds none.
- **Samples.** The [native samples workflow](https://github.com/bitmeadowhq/samples/actions/workflows/samples.yml)
  builds each supported package with ordinary SwiftPM on Ubuntu and macOS.
  Repository changes exercise tracked pins. Release runs resolve the
  selected tag in a disposable checkout. Each sample's `platforms` file
  limits its supported hosts.
