# Collider build qualification

## Invariant

A reuse contract is a row of the invalidation matrix that a check holds on
every change: it names what a change must reach and what it must leave. A
stale hit blocks further reuse, so a row that must reach a key and does not
is a failure, never a recorded exception. A build measurement compares runs
of one selection on one host from caches the trial controls. Carry the
fixtures and [measured budgets](../architecture/system-architecture-qualification.md#dependency-enforcement-baseline)
through every domain move and the final SDK audit. Keep local cold
execution, warm reuse, verified remote restoration and hosted scheduling
separate.

Each section keeps the check to repeat, its latest result and the findings
that explain a rule. Earlier runs and superseded figures stay in the
repository's history.

## Invalidation matrix

Each row changes one thing about a checkout and states the keys it must
reach and the keys it must leave. `TestInvalidationMatrix` in
`collider/internal/framework` holds every row on a fixture checkout that
carries Collider's own recipes beside a small product, deriving keys with
`plan.Keys` and no compiler, so it runs with Collider's Go tests on every
change. A row models what a compiler would write in one of two ways: every
output follows its producer's key, the widest a change can reach, or a
framework's interface and binary module stay as they were, which is what
the compiler writes for an edit its clients cannot see.
`TestCatalogKeys` in `collider/internal/catalog` derives every key without a
store. Its declaration and independent edit cases share one checkout
snapshot. The repeat case reads the checkout again. Its environment case
reads from every key what the task can see of the system: only a Linux
task reads a tree, a task that names a host package layers none, the
tasks that name one are the SDK consumer check, the Wayland benchmarks,
the suite that starts sessions and the three device lanes, and the JDK,
the Android SDK, Gradle, the Maven repository, the NDK and the browser's
libraries are each read by their own tasks alone.
`TestEveryRootLayersTheTreesItsLayersAreOver` in
`collider/internal/environment` holds each environment to its trees'
declaration. `TestResolutionsAgree`
requires each task's key and its run to read one description on both roles.

| Change | Reaches | Leaves |
| --- | --- | --- |
| None, or documentation only | Nothing | Every key |
| Mac shipping package optimization | First-party shipping Swift compiles and their consumers | Development, Linux, Android and DocC |
| Mac shipping install path for one unit | Its shipping link and consumers of its tree | Compiles, interface reports and other configurations |
| XCFramework staging implementation | Mac SDK slice, its checks and the release join | Framework builds, Linux slice and DocC |
| Private body, compiler inputs unchanged for clients | The framework's compile and library on every role and configuration, the links of programs above it, their lanes | Every program's objects, every other framework's compile, the public-interface checks |
| Public or package interface, serialized body | Every compile, link and lane that consumes the framework | Frameworks below it and beside it |
| Test source | That suite's objects, link and lanes | Every framework and every other program |
| Native dependency definition | The Linux tasks that ask pkg-config about it | macOS tasks, and Linux tasks that link no such library |
| Lane execution or session prefix installation recipe | Test and sanitizer lanes | Frameworks, program objects and links |
| Sanitizer runtime policy | The address lanes | Every build task and every other lane |
| Recipe source | Every task of the recipe | Tasks of recipes that do not import it |
| Framework compiler sandbox policy | Framework compilation | Skia prebuilt. A change to the common sandbox implementation reaches both recipes |
| Planner, catalog, command and declaration sources | Nothing | Every key |
| Hosted availability policy, or the targets a task is for | Nothing | Every key |
| Checkout layout: the directory a task executes in, or the one a tree is extracted to | Every key | Nothing |
| Toolchain: the declared Xcode, or the Swift tree's digest in the lock | The role that builds with it | The other role |
| One environment tree's digest in the lock | The Linux tasks whose roots hold that tree and what consumes them: a system header reaches every compile, and the test tree reaches the lanes alone | Tasks whose roots hold other trees alone, and every macOS key. Node, the JDK, the NDK and the Android SDK reach no framework, test or sanitizer task |
| A Mac's own files: a Homebrew package, a file under `/usr/local`, `/Library` or the home, the Command Line Tools, the Metal Toolchain | Nothing | Every key and every macOS output |
| A second Xcode installed on a Mac, or selected for it, while the declared one is present | Nothing. The SDK consumer check refuses a host that selects another | Every key and every macOS output |
| A variable in the caller's environment on a Mac, `DEVELOPER_DIR` and `SDKROOT` included | Nothing | Every key and every macOS output |
| The directory a Mac keeps the declared Xcode in | Nothing | Every key and every macOS output |
| A Mac's system volume unsealed | Every macOS task that host executes, under keys of its own. Publication and reproduction refuse it | The keys other hosts derive |
| The profile's text in `internal/process`, or the fixed environment in `internal/macroot` | Every task of the recipes that import the package | Tasks of recipes that do not |
| A host package's declared version | The lanes that run on the host and name it, and the SDK consumer check for what the stock toolchain asks of a host and the packages its README names | Every task that runs in a root |
| An environment's layers or mounts in `internal/linuxroot` | Every recipe that builds a root | Recipes that import no root |
| Configuration flags | That configuration's tasks | Other configurations |
| Import on Linux alone | The importing module's Linux tasks and what consumes them | Every macOS key, the Android host, unrelated Linux frameworks |
| Import on every platform | The importing module on each role, and the package Android builds | Frameworks that do not consume it |
| Policy alone: a module stops being public | The public-interface check of each public framework that can import it, over the interface it already has | Those frameworks' compiles and every program's objects |
| Ownership alone: a module's domain or shipping targets | Nothing | Every key |
| File in the submodule directory a module includes from | That module's compiles, the SDK sources that stage it and what consumes them | Modules that do not consume it. An edit elsewhere in the submodule reaches nothing |
| Module move | The module's own tasks and their consumers | Everything else |

### Independence fixtures

When the [Windows development checks](../platforms/windows/windows-vulkan-app-host-plan.md#linux-development-checks)
land, change Proton alone and require unchanged executable and DLL keys.
Change the Linux cross-toolchain alone and retain the native Windows
reference build. Change Win32 presentation and revalidate both Windows
build paths while retaining Linux and Android application builds.

`TestLinkOnlyDependencyDoesNotSupplyInterfaces` checks both desktop
roles. Link a private adapter that imports another public provider.
Only the directly imported base is visible to the editor and compile.
The interface check reads the base and the framework under test.
The link includes the adapter, the provider and the shared base.

The [catalog test](../../collider/internal/catalog/independence_test.go)
follows consumed outputs with stable interfaces for implementation edits.
The [system qualification](../architecture/system-architecture-qualification.md#real-client-and-control-edits)
compares real keys, compiler actions and executed consumers. Preserve
each row against the [qualified graph](../architecture/system-architecture-qualification.md#reproduce-the-graph).
Android stages only the Vulkan sources selected for that target.

| Edit | Must rebuild and revalidate | Must remain reusable | System phase |
| --- | --- | --- | --- |
| Wayland client dispatch | Client dispatch and affected application and shell links and tests | Compositor policy and server builds | 2 |
| Linux evdev translation | Linux translator and affected input paths | Portable input and UI compiles, macOS translator | 3 |
| Wasm SDK, target options or runtime | [Wasm build or execution consumers](../platforms/web/web-platform-qualification.md#build-and-reuse) that read the change | Native framework and host-tool keys | 3 |
| Browser binding or canvas implementation | Browser fixture and dependent packaging | Portable Wasm without application bindings, native offscreen rendering | 6 onward |
| Skia drawing implementation | Drawing backend and its rendering workloads | Scene planning and application semantics compiles and device-free tests | 4 |
| Android surface lifecycle | Android host and affected lifecycle checks | Linux products and their tests | 6 |
| Linux DMA-BUF import | Linux integration and affected client and compositor checks | Android host and its shared Vulkan compilation | 6 |
| Shell bar implementation or PAM template | Native shell prefix | Session and compositor prefix | 8 |
| Supervisor implementation or session desktop entry | Session and compositor prefix | Native shell prefix | 8 |
| Compositor control channel interface | Transport tests and session prefix | Control message module and tests, session messages | 8 |
| Public GPU device implementation | GPU backend and affected standalone and exchange fixtures | Desktop renderer compilation and independent renderer tests | 9 |

Compare actual compile, link and validation keys and run the affected
consumers. A combined interoperability test follows both participants.
Change a shared Vulkan capability used on Linux and Android as a positive
control and verify that both consumers see the change. Record missing
device evidence separately from build coverage.

### On the real compiler

The model rows repeat on real sources by editing one file of a framework
and building the lanes above it. On the frozen Wayland server sources,
with `bindings/wayland/Sources/WaylandWire/Encoder.swift` and the wire and
loopback lanes beside the address wire lane, 47 tasks:

- A private edit to a function body executed 13 tasks: the module's
  compile in both configurations, its library and the three libraries that
  load it, the two runners' and the sanitized runner's links, and the three
  lanes. No objects task and no other framework's compile ran. The
  module's binary module, documentation and interfaces were byte-identical;
  only its objects and its source locations changed.
- A new `package` member executed 19 tasks: the same, and the compiles of
  the three frameworks above the module and the objects of all three
  runners.
- Restoring the source resolved all 47 tasks from the cache both times.

### Module moves

A move changes a module's path and nothing else it declares. Compare the
move with its predecessor on both roles.

- **Graph.** Write the [architecture report](../architecture/system-architecture-qualification.md#reproduce-the-graph)
  before and after. Map the old paths to the new and require identical
  declarations, order, roots, reached sets, generators and tasks.
  [Placement](collider-architecture.md#frameworks) fails catalog
  construction, and Collider's tests compare the declarations with the
  checkout.
- **Keys and outputs.** Save `collider plan --json` and the `--results`
  of the same selection on each side. Compare them with
  `collider explain --from … --to …`. New keys belong to the module's
  own tasks and their consumers. Compare every output slot, at changed
  keys too. A moved module's objects, binary module and ABI descriptor
  record the new paths and its interface stays identical. A relinked
  ELF file differs in build identifier, dynamic strings and debug
  sections with identical code and data. An installed prefix keeps its
  entries, types and modes. A product that stages no moved source stays
  byte-identical.
- **Reuse.** Plan the unchanged selection again. No task of the host's
  role executes.
- **Consumers.** Run the lanes whose keys changed. Add an
  [independence row](#independence-fixtures) at the new path when the
  move separates two owners.
- **References.** Search every tracked file for the retired path,
  including relative includes, globs, computed paths and resource
  lookups. Run `tools/check-hygiene.sh` and Collider's Go tests.
  Restart SourceKit-LSP, because the build server reads the graph when
  it starts. Resolve a definition and its references across modules
  from the new path.

Moving the 20 backend roots changed 449 of 1,643 release keys and reran
34 of 107 Linux lanes and 7 of 20 Mac lanes. Moving the 81 desktop roots
changed 442 keys and reran 53 Linux lanes. Its 48 relinked binaries
differed in build identifier and dynamic strings alone. An edit to the
framework recipe package in the same change gives nearly every task a
new key and hides this accounting. Compare output slots then: the 18
platform roots moved beside such an edit, and 2,443 Linux slots stayed
identical.

### Mac package interfaces

Use a newer Xcode than the declared release. Run
`collider build test.AppTests.macos-arm64` on a revision with
attested macOS frameworks. Compare `collider plan` with the resolved
keys and action records. Expect library hits and package interface
reloads, with no framework source compiles. Compile the tests again in
a second checkout with a test-only edit. The host modules must survive
removal of the first run's working directory. A testable import must
still see the complete module.

Change the body of a geometry operation. Require only that framework to
compile from sources. Expect dependent relinks. Then add a package member
and require the dependent compile keys to change. Restore the source
and check reuse. Keep these checks separate from the staged public
[SDK audit](../architecture/system-architecture-qualification.md#post-split-sdk-audit).

### Native SDK delivery

Compare `collider plan` and the run record for `sdk.consumer` and
`sdk.release-check` on each role. On macOS follow the shipping compiles
through the public interface report, framework links and `sdk.slice.macos`.
Changing a consumed module body can invalidate shipping clients even
when development release clients reuse their interface keys. Editing
only the SDK README should reuse all framework products and both surface
reports. Verify both consumers again when the package digest changes.
For Linux runtime prefixes compare the installed interfaces with the
public modules reachable from that prefix. Reject package and private
interfaces. Check each staged slice before publication. Repeat the
focused external consumer checks against the published tag.

A version is built and run once, as its
[candidate](#unified-promotion), and read back once it is public. From
`collider/`, set `NUCLEUS_SDK_VERSION` to a public version and
`NUCLEUS_SDK_COMMIT` to the commit `collider ci versions` lists for it, and run
`collider --go-tool test -v -count=1 -timeout 15m -run '^TestPublishedSDK$' ./internal/fixture`.
Require a clean public resolution, a lockfile that holds the version at
that commit, and isolated build, cache, security and configuration
directories. The resolution downloads the binaries the manifest names for
the host and builds nothing. The [samples workflow](https://github.com/nucleus-os/samples/actions/workflows/samples.yml)
owns application builds and tests separately. Read its result for the
tag among the SDK repository's
[Samples runs](https://github.com/nucleus-os/nucleus-sdk/actions/workflows/samples.yml),
each named for its version.

The macOS candidate holds each version to the one before it. It builds
only the GPU and Foundation executable products against the newest public
version, in a resolution of its own, saves those two executables and
removes that build. It then builds the full consumer package against the
candidate, so new application APIs need no historical counterpart, and
runs the saved executables beside the candidate's frameworks without
rebuilding them. A candidate whose tree the newest version already holds
is held to that same version. `lastUnrelated` in the consumer fixture
names the newest version whose executables the next need not run: 0.7.0,
which delivered sources alone. A deliberate break of the interface the two
executables link names the newest public version there in the same change.
Compare framework checksums before attributing a pass to binary changes.
Before offering shared deployment, additionally check the exact minimum,
an older runtime and a different ABI family. Require rejection of incompatible
runtimes before application initialization.

For [SDK documentation](../distribution/swift-sdk-distribution.md#sdk-documentation),
follow the Pages root to the newest site. Check the declaration tokens
in `data/documentation/nucleusui/rect.json`, resolve the referenced
geometry type and load the preceding version's landing page and module data.

#### Platform packages

`sdk.package.linux` and `sdk.package.macos` are each one target's complete
package, [qualified alone](ci-architecture.md#release-qualification). Export
one with `collider build --output sdk.package.linux:release=FILE sdk.package.linux`.
Its manifest names one platform and fails on any other with the platform it
supports. It carries the products, usage instructions, SDK skill, notices
and that target's ABI baselines and assets, and no documentation site.

Read `releases` in `collider ci jobs` for each release's gates, checks and
inputs. A package's checks hold every task of its own target with the
shared ones and none of the other target's. Compare the keys of three edits
with the unedited tree. A task below a changed one has no key until that
task is built, so build the Linux package to see what the edit reaches.

| Edit | Changes | Must keep its key |
| --- | --- | --- |
| A public member of a shared framework | Both slices, both surfaces, both release checks and consumers, the documentation | The prebuilt Skia bundles |
| A Linux implementation that ships as source | `sdk.slice.linux`, its release check and consumer, `sdk.package.linux` | Every macOS task, the documentation and, once built, `sdk.surface.linux-x86_64` |
| The package README | Both slices, both release checks and consumers, both packages, the documentation | Every framework product and both surfaces |

Suspend a role and require the other target's package to qualify with its
own consumer check: `collider ci qualify` names it qualified and records
the evidence, and the suspended target's package is held. A changed digest,
a missing proof, a failed required check and a pull request each leave a
release unqualified. The tests in `collider/internal/product` and
`collider/internal/cijobs` hold those rejections. Read the hosted verdicts
from the `hosted-qualification` artifact.

[Run 50016215382](https://github.com/nucleus-os/nucleus/actions/runs/50016215382)
qualified the macOS package with the Linux target suspended, and
[run 50052374976](https://github.com/nucleus-os/nucleus/actions/runs/50052374976)
the Linux package with the macOS role suspended: each held the other
package and `sdk.release` with the suspension's reason.
[Run 50036436783](https://github.com/nucleus-os/nucleus/actions/runs/50036436783)
qualified both. A package qualifies again at each later revision from its
recorded inputs under that attempt's own gates.

#### Platform publication

Each qualified package is [published alone](../distribution/swift-sdk-distribution.md#publication-contract)
by its platform's own [chain of jobs](ci-architecture.md#jobs). Exercise a
change to those jobs, the publisher or the records on protected main, and
read each row from the run and from the public repository:

| Event | Required result |
| --- | --- |
| A Mac job fails and Linux passes | `package-linux`, `publish-linux` and `consumer-linux` succeed while the run fails on the Mac job. No macOS tag appears. |
| `linux-x86_64` is suspended | The macOS chain qualifies its package and publishes it unless it is already public. `sdk.package.linux` and `sdk.release` are held. |
| `plan`, `hygiene` or the Linux Collider check fails | Neither package job runs and nothing is published. |
| A later revision assembles the same package | The package job qualifies the release at the later revision and finds the package public and consumed. The publisher and the consumer are skipped. The tag, its commit and both records are unchanged. |
| The same package is published again without a record of its consumer | The publisher reports the tag already published, and the consumer runs and records its result. |
| `main` advances before the publisher starts | The publisher publishes nothing and the consumer is skipped. |
| The publisher stops before pushing the tag | No tag exists, and the next publication completes it. |
| A release's asset answers 404 just after the release is published | The publisher asks for it again for up to a minute. Any other answer fails at once. |
| The public consumer fails | The publication is recorded without a consumption, and `collider ci publication` fails naming it. |

From `collider/`, set `NUCLEUS_SDK_REVISION` to the public commit and
`NUCLEUS_SDK_TARGET` to its target and run
`collider --go-tool test -v -count=1 -timeout 25m -run '^TestPublishedPlatformSDK$' ./internal/fixture`.
On the platform's role it requires a clean resolution, a lockfile that
holds the revision and no version, a build and running clients. On any
other host it requires the package to fail naming the platform it
supports. Read `collider ci publication RELEASE REVISION` for the
qualification, the public tag and commit, and each consumer's result.
Resolve a client that declares `from:` afterwards: it must still select
the newest `0.N.0`, and `git ls-remote --tags` must show the platform tags
beside the versions.

`TestPlatformPublication` in `collider/internal/release` drives the
publisher against a local repository: a digest that does not match the
archive, an interrupted push and its retry, a repeated publication, five
simultaneous publishers, a tag that already holds another tree, and a
version published beside the platform tags. `TestPublishedAssetIsAwaited`
serves an asset on the third request and requires its digest, and requires
a server error to fail on the first. The tests in
`collider/internal/product` hold that a publication and a consumption are
read only for their own release, package and consumer and only under
protected main's proof.

[Run 50025349142](https://github.com/nucleus-os/nucleus/actions/runs/50025349142)
published the first macOS package while the run failed on two Linux tests,
and [run 50036436783](https://github.com/nucleus-os/nucleus/actions/runs/50036436783)
the first Linux package. Each publisher pushed one `platform/TARGET/DIGEST`
tag as a child of the SDK's `main`, which stayed where it was and started
no sample run, and each consumer pinned that commit, built and ran. On the
other role the pin failed naming the platform it supports, and a client
declaring `from: "0.1.0"` still resolved the newest version.
[Run 50030209639](https://github.com/nucleus-os/nucleus/actions/runs/50030209639)
assembled the same macOS package at a later revision: the package job
qualified it, found it public and consumed, and no publisher or consumer
ran. In [run 50226981673](https://github.com/nucleus-os/nucleus/actions/runs/50226981673)
a release's asset answered 404 one second after the release was created,
which is why the publisher waits for a missing asset.

No protected run has failed `plan`, `hygiene` or the Linux Collider check
since the chains landed, and none has failed a Mac job while Linux
published. `TestAReleaseQualifiesOnItsOwnEvidenceWhileAnotherTargetFails`
in `collider/internal/cijobs` holds both rules: a gate that did not succeed
blocks every release that requires it, and a package qualifies while
another target's job fails. Each package job also waits for `plan`,
`hygiene` and the Linux Collider check to succeed before it starts, and the
runs above show the second row from the macOS side. Read both rows from the
first protected run in which one occurs.

#### Unified promotion

`sdk.release` joins the two platform packages and the documentation, and
one version exposes it under the
[publication contract](../distribution/swift-sdk-distribution.md#publication-contract).
Exercise a change to the assembly, the delivery records, the publisher or
the [unified jobs](ci-architecture.md#jobs) on protected main, and read
each row from the run, from `collider ci publication sdk.release REVISION`
and from `collider ci versions`:

| Event | Required result |
| --- | --- |
| Both packages are public and consumed at the revision and the release is new | `sdk-candidate` passes on both roles, on macOS after the preceding version's executables ran beside the candidate. `publish-sdk` pushes exactly one `0.N.0`. `sdk-publication` resolves the version at the publisher's commit, then records the promotion and the publication. |
| A later revision assembles the same release | `sdk-bundle` finds it published. No candidate or publisher runs and no version appears. |
| A native target is suspended | `sdk.release` is held and `sdk-bundle` is skipped. The last version stays while the other platform publishes its package. |
| The suspension is removed | The first complete run promotes one version, which joins the package each platform publishes at that revision. |
| A package is qualified and its publisher or consumer did not finish | `sdk-bundle` reports the release unready, names the missing record and publishes nothing. |
| The candidate fails on either role | `publish-sdk` is skipped and no version appears. |
| The preceding version's executables fail beside the macOS candidate, or do not build against that version | `sdk-candidate` fails on macOS, `publish-sdk` is skipped and no version appears. |
| The run is repeated after the version's tag was pushed | The publisher names the same version, and the missing records are completed under it. |
| The public version does not resolve at the publisher's commit | `sdk-publication` fails before it records. The release stays incomplete, and the next attempt reads the version back again. |
| `sdk-publication` stops after the promotion and before the publication | The release stays incomplete. The next attempt finds the promotion at the same commit and records the publication. |

Export the release with `collider build --output sdk.release:release=FILE sdk.release`.
From `collider/`, set `NUCLEUS_SDK_CANDIDATE` to that file and run
`collider --go-tool test -v -count=1 -timeout 25m -run '^TestCandidateSDK$' ./internal/fixture`
on each role: a fresh application resolves the package through a SwiftPM
mirror of the public URL, downloads the binaries its manifest names, builds
and runs. Check that macOS downloads XCFrameworks without compiling Nucleus
sources, and that Linux builds from source with its native artifact bundle.
On macOS the test first links the two executables with the newest public
version and afterwards runs them beside the candidate's frameworks, as
[native SDK delivery](#native-sdk-delivery) describes.

Follow a version from `collider ci versions` to its promotion, then
`collider ci qualified sdk.release REVISION` for the release's inputs and
`collider ci publication RELEASE REVISION` for each package the promotion
names. A version without a promotion was published before the records
existed. The store also holds a consumption of `sdk.release` on each role
for the versions the retired `sdk-consumer` job built again after their
publication, 0.33.0 the last. Nothing reads those records now.

`TestAVersionIsExactlyThePackagesEachPlatformPublishes` in
`collider/internal/release` assembles a release from two packages and
requires the manifest sections, trees and assets to be theirs. It refuses a
shared file the packages disagree on, a platform declared twice, a download
the package's record does not name, an entry the record does not list, a
manifest for several platforms and a release without documentation.
`TestAVersionWaitsForEveryPackageItJoinsAtTheSameRevision` in
`collider/internal/cijobs` holds the readiness rule: a package unqualified
at the revision, qualified as other bytes, unpublished or unconsumed leaves
the release unready and named. It also holds that the release's own
publication completes it and that only a platform's package asks for a
consumer. `TestPublication` in
`collider/internal/release` drives the publisher's version mode against a
local repository: an archive that is not its digest, a retry, a damaged
asset, a release without documentation and a publication interrupted after
its tag, which the next one completes under the same version.
`TestAPromotionCoversExactlyItsVersion` in `collider/internal/product`
holds that a promotion is read only for its own version and only under
protected main's proof.

[Run 50036436783](https://github.com/nucleus-os/nucleus/actions/runs/50036436783)
promoted `0.29.0`, the first version from published packages.
[Run 50052374976](https://github.com/nucleus-os/nucleus/actions/runs/50052374976)
held that version through a macOS role suspension while the Linux package
advanced, and [run 50056053102](https://github.com/nucleus-os/nucleus/actions/runs/50056053102)
removed the suspension and promoted `0.30.0`, which joins the package the
suspended run published with the macOS package already public. Its second
attempt repeated every job, found the release public and added nothing.
Both versions and every platform pin stayed usable afterwards. The two
versions' qualifications name 177 inputs each, 172 of them the same key
and product.
[Run 50331752118](https://github.com/nucleus-os/nucleus/actions/runs/50331752118)
carried the chain that ends at `sdk-publication`. It rebuilt nothing and
read `0.33.0` published with nothing missing. A version promoted through
that chain stays [open](#open).

#### First binary release

[SDK 0.8.0](https://github.com/nucleus-os/nucleus-sdk/tree/0.8.0) came
from `d37442af` in [protected verification](https://github.com/nucleus-os/nucleus/actions/runs/49620988921).
Its sample jobs were cancelled. Independent clean resolutions of the
[pinned samples](https://github.com/nucleus-os/samples/tree/7f1eba9997297cb0916a0a8248d907324889888a)
passed on Linux and Xcode 27.3. The [macOS manifest](https://github.com/nucleus-os/nucleus-sdk/blob/0.8.0/Package.swift)
declared 39 binary targets and zero Swift source targets.
Four applications built on both hosts.
The persistence test passed.
The GPU example built and passed 36 tests on macOS. The GPU and Foundation
clients ran on both hosts. Linux also ran the desktop and session
client. Both saved macOS clients passed the same-tag replacement control.
The [Pages root](https://nucleus-os.github.io/nucleus-sdk/) selected
0.8.0, [NucleusUI.Rect](https://nucleus-os.github.io/nucleus-sdk/0.8.0/documentation/nucleusui/rect/)
linked to [NucleusGeometry.Rect](https://nucleus-os.github.io/nucleus-sdk/0.8.0/documentation/nucleusgeometry/rect/)
and [0.7.0](https://nucleus-os.github.io/nucleus-sdk/0.7.0/documentation/)
remained available.

A standalone Ubuntu build of the samples found `xf86drm.h` missing, which
the complete Linux role had supplied: install `libdrm-dev`, `libgbm-dev`
and `pkgconf` with the SDK development packages. The samples workflow's
hourly schedule never fired in its first nine hours, so the SDK repository
starts a Samples run itself when a version's tag is pushed.

### Current excess reach

Excess reach stays in the matrix as the row's current bound.

- A native dependency's definition reaches every Linux task that asks
  pkg-config about that library, including compiles whose flags it leaves
  unchanged.
- A lane keys on every library its closure loads, so a private edit reruns
  each lane above the framework even when the test never loads the edited
  code.
- A private edit relinks every library that loads the framework, because a
  library's key names the libraries it links against by content.

## Equivalence of the split build

Compiling programs apart from linking builds the same code. For the
Wayland benchmark product on Linux, the executable and each of the 66
libraries it loads have byte-identical code and data sections whether the
combined or the split recipes built them, with the same needed libraries
in the same order. The bytes that differ are the build ID, debug
information, the Swift module hash, the symbol table's object file names,
and run paths that name a dependency's tree by its digest. The release and
AddressSanitizer lanes of the frozen Wayland selection pass, and the macOS
test lanes pass with the split link and its debug symbol collection.

## Measuring a build

A trial runs in a worktree of its own at the revision it measures, against
a cache named by `COLLIDER_CACHE`, while no other build, test or benchmark
runs on the host. It never touches the account's cache.

1. Seed a cache once with the products the selection consumes and does not
   measure, such as the Skia prebuilt and the third-party package sources.
   Remove its compiler module cache: the compiler binds one to its path, so
   a copy of it fails every compile.
2. Cold: copy the seed to a fresh cache, remove the worktree's `.nucleus`,
   build the selection, and keep the run record. Repeat.
3. Warm: build the selection again against the last cold cache, keeping
   each run record.
4. Read the samples with `collider report --trials RUN...`, which prints
   each measure's sample count, median, range and spread, and a
   nearest-rank 95th percentile only from twenty samples.

Use the same checkout for timing trials. For reproducibility, compare
each task's key and each output digest across independent cold builds.
Vary the checkout root and account cache separately, and repeat beside a
resolution the checkout keeps open. Exercise
navigation from the consumer checkout with its own index.

### Linux compiler reproduction

Run `collider --go-tool test ./internal/framework -run TestReproduceFrameworkObjects -count=1`
from `collider/` on Linux. The test reads the environment's trees from
the account and is skipped on a host that has assembled none:
`collider environment provision` assembles them. The test builds
a native library, a Swift framework importing it and a Swift Testing
program in release, AddressSanitizer and UndefinedBehaviorSanitizer
configurations. The library's header carries checked arithmetic, whose
report names the header. The test keeps every plan open, so the next
resolution of a checkout runs beside the one before it, then
repeats in another checkout. Each resolution uses an account cache that
holds the trees alone and an empty product registry. Both programs must
report the checkout-relative source path. Every key and every output
digest must agree. On 2026-12-17 the three resolutions agreed on 60 keys
and output digests in roots.

For a mismatch, compare the object archives before following changed
link keys. Inspect ELF sections and DWARF compilation units. In the
original same-path reproducer, the changing split DWARF identifiers
named freshly imported Clang modules. Restoring archived timestamps
stabilized the Tracy and WaylandServer objects. Keep normal timestamp
validation for changed headers: a module built from headers at one
constant time is never rebuilt for a header change of equal size, and
one built at time zero is never checked against a time again.
[Extraction](collider-architecture.md#execution) gives an archive's
entries a time its bytes choose, which fixes the times and keeps the
validation. Changing cache roots also changed the
recorded module paths. Changing checkout roots exposed a separate
incremental LLVM hash even when the remaining sections agreed.

A hosted reproduction also catches a tool the key does not name. In
[run 50030209639](https://github.com/nucleus-os/nucleus/actions/runs/50030209639)
the Linux role repeated the 88 tasks its package reads and 87 matched.
`skia.prebuilt.linux-x86_64` differed in 12 of its 21 libraries, each by
the 37 bytes of a compiler revision in the `.comment` section of its C
objects. Skia's build named its compilers `clang-21` and `clang++-21` and
searched the caller's path. The Swift toolchain carries a `clang-21` of
its own ahead of the system's, so it compiled every C source while Ubuntu's
`clang++-21` compiled the C++. The stored product came from the Swift
release before 6.4.4, and Skia's key names the Ubuntu package alone, so
the change of Swift release moved the bytes and not the key. Skia's
commands now search `/usr/bin` and `/bin` alone on every role, as the other
recipes that build with the system's compiler do. Rebuilt on a workstation,
all 3,054 objects of the Linux tree name the one Ubuntu compiler, and
[run 50036436783](https://github.com/nucleus-os/nucleus/actions/runs/50036436783)
reproduced the hosted rebuild. The macOS tree kept its bytes under the new
key. To attribute such a difference, extract the same member from both
copies under the run's `differences/` directory, compare the objects byte
for byte and read `readelf -p .comment` from each.

The Linux build relocates. A clone at another path, with a cache holding
only acquired sources, executed the full Linux selection to equal keys and
equal outputs apart from the benchmark measurements. A C compile names the
checkout's include directories relative to it, because Clang applies no
prefix map to the location of an UndefinedBehaviorSanitizer check: three
sanitized object sets once named their checkout that way.

To repeat the frozen Wayland server selection, which compares two builds
at one checkout path with separate account caches, pass these lane names
to `collider build`:

```sh
collider build \
  test.WaylandWireTests.linux-x86_64 \
  test.WaylandLoopbackTests.linux-x86_64 \
  test.WaylandServerTests.linux-x86_64 \
  test.RenderServerRuntimeTests.linux-x86_64 \
  test.CompositorWaylandRuntimeTests.linux-x86_64 \
  test.libwayland-current.linux-x86_64 \
  sanitize.address.wayland-wire.linux-x86_64 \
  sanitize.address.wayland-resource-failure.linux-x86_64 \
  sanitize.address.compositor-wayland-release.linux-x86_64 \
  sanitize.address.compositor-wayland-lifetime.linux-x86_64
```

### Mac link relocation

A Mac product is the same bytes from any checkout directory. Run
`collider --go-tool test ./internal/framework -run TestReproduceFrameworkObjects -count=1`
from `collider/` on a Mac. The test builds the same native library,
Swift framework and Swift Testing program as on Linux, in the release
configuration and in one whose libraries write symbol bundles, then
again beside the first plan, which it keeps open, and in a second
checkout, each with an empty account cache. Every key and
every output digest must agree. With the earlier link recipe it reports
each library tree, each program tree and the keys that follow them.

For the real graph, build the same tasks in two checkouts of one
revision at different paths. Give the second its own `COLLIDER_CACHE`,
so it reuses nothing, and compare the keys and output digests of the two
`--results` files:

```sh
collider build TASK... --results first.json
COLLIDER_CACHE=/absolute/other/cache collider build TASK... --results second.json
```

For a mismatch, extract both trees and compare the images before the
bundles. `nm -ap` prints the debug map: an `OSO` entry per object and an
`a` entry per Swift module, each with a path from the task's directory
and a zero time. `dwarfdump --uuid` gives the identifier the signature
and the bundle follow. A bundle's `Contents/Resources/Relocations`
records the image's path as `dsymutil` was given it.

A task's directory outlives the task. In the first trial each task
removed its directory as it ended, and two Mac test programs failed to
build `Testing` from its interface: the compiler's shared module cache
named a module map that an earlier compile had read in another task's
directory, and it was gone when the later compile opened it. The
directories now last until the command's execution ends.

The directory names are part of every key: `internal/layout` holds them,
and every recipe's identity includes it. A change that moved a task's
directory once reached `android.bindings`'s debug strings and edited no
file of its recipe, so the store kept serving the old bytes under an
unchanged key until a sweep rebuilt it.

Hosted CI repeats the comparison on every protected push: each role's
[reproduction job](ci-architecture.md#jobs) rebuilds what the run built of
the releases from a second checkout in another directory of a fresh
runner. Each job's `results.json` artifact lists the tasks as `reproduced`.

The [sweep](ci-architecture.md#jobs) repeats every stored product that
follows its key, the lanes' records included, in the jobs the build
divides into. Dispatch it with
`gh workflow run reproduce.yml --ref main` once the revision's
verification has published. Read each job's summary: a task that
diverged names the archive entries that differ, and the job's
`collider-runs` artifact holds both copies under `differences/`. The
[sweep](https://github.com/nucleus-os/nucleus/actions/runs/50220122092)
of `b9c1227c` passed every job in its first attempt: 1,346 Linux tasks
and 303 macOS tasks rebuilt alike in a checkout at another path than any
job built them in.

## Graphics configuration changes

Land the existing-target checks with [graphics Phase 1](../graphics/graphics-backend-architecture-plan.md).
Add rows for new configurations as their consumers land. Compare the
planned work, resolved keys, materialized archive and header digests,
actual commands and executed tests in a clean and a warm checkout.

| Change | Must reach | Must remain reusable |
| --- | --- | --- |
| Windows Dawn-only dependency or option | Every consuming Dawn or combined build, affected links and graphics tests | Vulkan-only builds without that input, Metal and portable preparation |
| Target ABI, SDK or compiler | All artifacts consuming that target input and their affected consumers | Unrelated targets and independent host tools |
| DXC version, included HLSL or shader profile | Affected DXIL, consuming package or link and draw test | Skia builds that consume none of those inputs and unrelated shaders |
| Runtime launch override | Selection and execution trials | Every compiled and packaged artifact |
| App preference change | App configuration, affected assembly and selection tests | Identical Skia configurations and shader products |
| Add or remove a packaged backend | Affected link, SDK contents, availability diagnostics and launch tests | Existing independent single-path artifacts |

Inspect actual compiler and loader dependencies. A shared source pin or
recipe edit can affect all consumers. Isolate a backend-specific input
for the narrow invalidation trial. Reject stale hits and compare an
unchanged rebuild. Verify offline execution after host acquisition.

### Native frame planning

The system Phase 4 split reused Linux Vulkan `8858db7a16d5`, Android
Vulkan `b63a51359187` and Mac Metal `47a5b62ca8b9`. The Linux SDK
Skia bundle `3a618b9d0062` remained reusable. Android host
`8ece578ea438` built with the new graph. Both staged SDK clients
passed. The drawing and text bridges still share one Skia link image.
Collider checks them as one backend domain. Text shaping depends on
typography and its backend without a UI exception.

A walk edit reaches the packaged planner, native renderer and frame
comparison. A portable metrics edit reaches text layout and the
comparison without rebuilding the walk. A text service edit leaves
both the comparison and Android reusable. A DMA-BUF layout edit reaches
Wayland validation and Linux Vulkan while Android, Metal and the browser
remain reusable.
Repeat the [independence fixtures](#independence-fixtures) for these
cases.

### Windows Skia development evidence

The [translated rendering trial](../graphics/native-render-qualification.md#windows-graphite-execution-under-proton)
built Skia for Windows in two configurations outside the product graph:
Dawn with D3D12, and that plus Skia Vulkan. The Windows experiment has no
production task. Windows product keys, SDK header export and cross-host
reuse still require the [configuration trials](#graphics-configuration-changes).
Its findings hold for the recipe that replaces it:

- **Depfiles.** Ninja's `-d explain` showed a spurious rebuild when the
  Dawn helper wrote `Windows Kits` unescaped in its depfile. Escape spaces
  after path normalization.
- **Paths.** Separate output paths reached Dawn through generated source
  filenames. Mount the dependency inputs at `/windows` and each private
  build at `/out`.
- **Timestamps.** COFF objects carry one. Pass `/Brepro` to clang-cl
  during compilation as well as to LLD at the final link, and check each
  object's timestamp and DLL CRT directives. Two independent builds then
  produced identical generated include trees and the same Dawn archive.
- **Dawn as a product.** Retain the archive and its generated include tree
  together under one cache entry, and verify both on each lease. The
  consumer's GN overlay removes the nested build and reads the product.
  Finish the outer GN action before checking consumers, because its
  generated headers are side effects of producing the archive.
- **The local Ninja directory's key.** The host role, target and GN
  arguments, source pins, patch digests, Visual Studio manifest, sandbox
  layout, compiler environment and host tools.
- **Swift.** Compile NucleusGraphics as a static module: without `-static`
  the consumer imported local Swift symbols as DLL entries. Use the Swift
  toolchain's Clang and bridging headers together for the application
  units, with `/MD`, `/EHsc` and function-level linking.
- **ICU.** Linking Swift Foundation beside Skia's ICU duplicates
  `uprv_getDefaultCodepage`, `uprv_detectWindowsTimeZone` and
  `uprv_getWindowsTimeZoneInfo`. Prefix those private Skia ICU names in
  the Windows consumer flags, check the symbol tables again when either
  pin changes and package Skia's own `icudtl.dat` beside the image.
- **The importer.** Importing the native layout service to inspect an
  optional text position failed Swift 6.4.3's deserialization of the MSVC
  optional operator. Recheck that case on a toolchain change.
- **The Proton runner.** The fixture imports one restored build into a
  separate Collider cache, and its tree digest enters the KMS lane's
  inputs beside the executable digest. Changing the display server
  required no relink.

Each Windows trial left the Linux, Android and macOS Skia prebuilts
reusable and reran only the lanes its shared sources reached.

### Windows Dispatch products

After [local provisioning](../../collider/internal/fixture/testdata/windows/README.md#provisioning-record),
plan and build both exact names below. Repeat with a fresh absolute
`COLLIDER_CACHE` and then reuse that cache. Compare each run's key,
state and tree digest. Both local builds produced identical bytes.
The warm build reused both trees. Values are SHA-256 prefixes.

| Local task | Key | Tree | Verified Windows x64 outputs |
| --- | --- | --- | --- |
| `dispatch.windows-x86_64.games` | `b51fb9b88a95` | `4f3e16d0d3c9` | 27 Dispatch and 2 BlocksRuntime archive members with DLL CRT and zero timestamps |
| `dispatch.windows-x86_64.desktop` | `03807670e231` | `20e667962bf9` | 184 Dispatch and 20 BlocksRuntime DLL export names and ordinals matched the SDK |

The [recipe](../../collider/internal/windispatch/dispatch.go) acquired
Swift 6.4.3 Dispatch on the host. Extraction, patching, CMake and Ninja
ran offline with read-only SDK inputs `a603d303447a`. LLVM 21.1.8 and
CMake 4.3.4 differed from the declared Linux role. Keep these local
results out of hosted qualification.

The [invalidation test](../../collider/internal/windispatch/dispatch_test.go)
changed the games patch and observed only the static input key change.
Changing the main queue patch, an SDK header or an import library changed
both. Swift source patches and the stock DLL used as an export reference
changed neither. The [selection test](../../collider/internal/catalog/keys_test.go)
keeps these tasks out of hosted builds and wildcard selection.

The first static product rebuilt Swift concurrency. Subsequent builds
reported no Ninja work. The [scheduling probes](../graphics/native-render-qualification.md#windows-graphics-experiments)
and [Win32 panel](../graphics/native-render-qualification.md#windows-swift-transfer-panel)
consumed the extracted products. Both panel builds reused Dawn
`efdddee41292` and Skia `8191be0e2dff` and `396ec75e555a`. The two
headless lanes executed at `c43b5220a664` and `341882a27a59`. The Linux,
Android and macOS Skia tasks remained reusable. Swift Core, concurrency
and the Windows application remain fixture builds outside the catalog.

## Phase 5 scheduling trials

The [system comparison](../architecture/system-architecture-qualification.md#matched-cache-trials)
records the release selections these trials repeat: the Linux release and
AddressSanitizer lanes, and the Mac host and Apple GPU lanes. A paired
control and priority run matched every key and output digest and resolved
no throughput difference, so ready-action priority is qualified for
equivalence alone. On the Mac the generated resource accessor's timestamp
was fixed first: fresh compiler and product caches at one checkout then
agreed on every key and output.

The Linux compiler fixture reproduced a different `locations` digest
in the second checkout in release and AddressSanitizer builds. Swift's
file prefix map left the difference intact. Omitting module source info
made every shared output agree. Run the [navigation test](../../collider/internal/bsp/navigation_test.go)
with `collider --go-tool test -race ./internal/bsp -run TestCheckoutNavigation -count=3`
from `collider/`. It compiles a provider elsewhere, keeps the original
source accessible, synchronizes the client's SourceKit-LSP index and
asks for the definition of a call through Collider BSP. All three
trials on each host returned the consumer checkout's provider file.

At `9dd10890`, repeat the two release selections with independent compiler
and product caches at the same checkout path. The development machines
kept their normal toolchains and desktop load, including browser video
on Linux. No other build ran on either machine during its trials. The
Linux runs used two local seeds and three verified package hits. The Mac
runs used one local seed. Each row gives two trials, with the median
and observed range in seconds. Compilation sums overlapping actions.

| Selection | Executions | Outputs | Cold critical path | Compile | Warm critical path |
| --- | ---: | ---: | ---: | ---: | ---: |
| Linux release and AddressSanitizer | 227 | 494 | 150.2 (150.1–150.3) | 541.2 (540.1–542.3) | 1.6 (1.5–1.7) |
| Mac host and Apple GPU | 64 | 148 | 59.2 (59.1–59.3) | 127.0 (122.5–131.5) | 1.2 (1.2–1.3) |
| Linux Wayland server debug | 21 | 45 | 30.3 (30.3–30.4) | 30.2 (30.2–30.2) | 0.6 (0.6–0.6) |
| Mac host debug | 45 | 107 | 34.0 (32.9–35.1) | 51.5 (51.4–51.6) | 1.1 (1.1–1.1) |

All 232 Linux and 65 Mac release selection keys and all output digests
repeated. Comparing by task and slot with the
prior recipe removed 71 Linux and 22 Mac location archives. Every
retained digest matched, including the Mac shader and program trees.
Keep the Linux warm measurement with three remote hits separate from
the 0.6s all-local observation.

For debug use `collider build --debug` with
`test.WaylandServerTests.linux-x86_64` and
`test.MacHostTests.macos-arm64` on the respective hosts.
Seed only Mac Skia. All 21 Linux and 46 Mac debug keys and every
digest repeated. No warm run in the table executed a task.

[Slot tests](../../collider/internal/admission/queue_test.go) hold
the heavy slot while an independent queue runs. Check priority, bounded
overtaking, cancellation and full slot recovery, and that work which
runs alone starts beside nothing, holds back what arrives while it
waits and frees it when it gives up. The
[planner tests](../../collider/internal/plan/resolve_test.go) include
a proof arriving half a second after a manifest, a product visible at
the deadline, failure propagation, rejection on a producer's final lookup
and a nine-minute producer on a virtual clock. The first two fixtures
need two polls each. The long producer needs at most 40. The
[publisher test](../../collider/internal/product/pace_test.go) checks
concurrent dispatch, cancellation, exhausted transfers and rejection
without retry for a digest mismatch. Queue 100 independent requests at
one start per second on a virtual clock. A producer joining the queue
and making four sequential requests finished at 103s with equal priorities
and within 8s with downstream priority. Both schedules took 103s overall.
This comparison isolates admission from network latency and signing.

## Hosted publication burst

The runs recorded here had a product job that hosted CI no longer has:
`linux-x86_64-benchmark` built the benchmark programs and measured them
on a hosted runner. [No hosted job measures](ci-architecture.md#jobs)
now, so its waits, requests and durations below describe those runs
only, and a comparable rebuild has one product job fewer.

A change to shared recipe code rebuilds every product, and every job then
publishes at once. Compare one broad rebuild with another for publication
overhead, and use a separate incremental run to check reuse. Download each
job's `collider-runs` artifact, run `collider explain --from OLD --to NEW`
on the run directories and `collider report --json` on each, and count
registry requests across spans without adding overlapping durations. Join
the role traces with `collider report`. For each `await` that ended in a
hit, join by full key to the producer's `publish` end by the
[handoff procedure](ci-diagnostic-artifacts-contract.md#reports), exclude
waits that began after publication and report clock inversions separately.

| Finding | Evidence |
| --- | --- |
| The registry throttles an unpaced burst | The registry reported 2,000 requests a minute. Two broad rebuilds counted 9,336 and 10,057 throttle retries and over 1,100 transfer restarts each, and each failed a publication that exhausted its retries. |
| Pacing removes the retries | At 1,800 starts a minute for the run, [divided among its jobs](ci-architecture.md#registry-scheduling), a [broad rebuild](https://github.com/nucleus-os/nucleus/actions/runs/49182834645) of 1,211 executions recorded no retry and no blocked task. Preserve that limit. |
| Arrival order starves handoffs | Paced in arrival order, 225 handoffs took a median of 89 s and a 95th percentile of 229 s after publication. Downstream priority brought the median to 56 s and left the tail at 342 s. |
| A reader needs consecutive turns | Each registry operation takes several round trips. `TestVerificationUnderSustainedPublication` holds that a reader is served between writers: permitting one bypass per oldest grant served it in 24 s where seven took 48 s. |
| Job roots are the unresolved tasks | A warm recovery made 495 verified hits to execute seven tasks. Each job's roots are [limited](ci-architecture.md#jobs) to what the complete plan leaves unresolved. |
| Signed results replaced detached proofs | [Signed result transport](#signed-result-transport) cut the registry starts of a broad Linux rebuild from 27,508 to 7,347. |

`TestCatalogKeys/ShippingPolicy` holds the reach of the shipping
configuration with every output following its key: package optimization
changed 97 keys of the 1,642-task graph and a single facade's run path
five. Enforce the affected products instead of freezing the graph's size.

### Runtime assembly

Assembly runs in the job that builds the trees it installs. As a job of
its own it shared all 205 prerequisites with the tests job and spent 124 s
of its 124 s fetching the same 93 trees, 132,186,624 bytes, in each of
three rebuilds. No registry schedule removes the cost of reading an
entire build on another runner.

Run [the placement tests](../../collider/internal/cijobs/jobs_test.go)
in both configurations. Check that assembly and every tree it installs
share one job, that a lone assembly miss schedules only assembly, that
no job measures and that the job building the benchmark programs runs
`test.benchmark-budgets`. Compare the hosted runtime
archive digest, transfer bytes and execution time. Report eliminated
waits separately from the delays of surviving pairs.

In the [combined job](https://github.com/nucleus-os/nucleus/actions/runs/49202431851/job/151363120906)
assembly executed in 0.20s with three local extractions and no transfers.
The archive matched the separate job's SHA-256,
`a7740ba2c9821898df1a31c91e7440fd807b5136484307189dd1ddecf7c7f9bd`.
Publication rose from 33.1s to 111.0s. From the start of execution to
the end of publication, including storage, the interval fell from
158.6s to 112.0s. The combined job executed 494 tasks and reused eight.
It removed 205 repeated resolutions, including 65 waits that spanned
publication on the previous run. Exclude those waits when matching
surviving producer and consumer pairs.

| Measure | Separate runtime | Combined |
| --- | ---: | ---: |
| Verified hits / polls | 337 / 716 | 132 / 585 |
| Median / p95 of all handoffs | 116.9 / 314.8s | 45.2 / 120.9s |
| Median / p95 of 90 common pairs | 58.9 / 134.4s | 46.3 / 120.9s |
| Summed publication / slot wait | 66h27m / 1h38m20s | 65h34m / 41m24s |
| Workflow runner seconds | 12,235 | 10,626 |
| Trace wall / critical path | 34m12s / 33m57s | 35m12s / 34m28s |
| Workflow elapsed | 36m06s | 37m11s |

### Shared dependency delivery

On a broad rebuild compare the producer's link, upload, prerequisite
wait and publication with the consumer's verified hit, first transfer
and first compile. Inspect both jobs' traces. Transfers can overlap, so
use the union of their intervals for elapsed time. Check request counts
per published task, retries and the last finishing job. Compare warm
selections separately. A lane edit must preserve compilation and linking
in the invalidation matrix.

The [planner tests](../../collider/internal/plan/publication_test.go)
exercise five local tasks on a virtual clock. Each executes for 1s,
uploads for 3s and proves for 2s. Waiting for every publication would
take 30s. Releasing verified inputs locally takes 14s, the first
execution and upload plus five ordered proofs. Hold a proof open and
check that the dependent can read and stage its bytes, another job
waits for publication and a refused proof blocks publication even
through a hit. This measures scheduler behavior under fixed delays.

### Signed result transport

Run the [registry tests](../../collider/internal/product/proof_test.go)
and [publisher tests](../../collider/internal/plan/publication_test.go).
Reject changed keys, slots, descriptor fields, duplicate layers and missing
proofs. Check cancellation, failed prerequisites, conflicting output and
shared upload retries. A compiler recipe change leaves pinned source
acquisition reusable. A proof transport change leaves task keys intact.

From `collider/`, set `COLLIDER_REPLAY_RUNS` to the directory of extracted
Linux run artifacts and run
`collider --go-tool test -count=1 -v -run TestRegistryReplay ./internal/product`.
The replay preserves output equality and per-job caches with small local
payloads and test signatures. Count staging and publication only. With
fresh task keys and an initially empty HTTP registry, the 1,273 tasks
from [the broad run](https://github.com/nucleus-os/nucleus/actions/runs/49609643680)
used 8,369 requests, including 1,748 blob writes. Repeating with different
keys and warm content used 4,873 requests and zero blob writes. The
[199-task run](https://github.com/nucleus-os/nucleus/actions/runs/49594369954)
used 1,324 and 756 respectively. Measure real signing, transfer latency,
concurrency and handoff in hosted runs.

Compare the broad run above with [signed results](https://github.com/nucleus-os/nucleus/actions/runs/49617139814)
using `collider report --jobs 'linux-*' --json RUN_URL`. Both Linux sets
passed with 1,273 executions and 187 hits. The same 1,270 non-benchmark
tasks returned identical output maps. Both workflows lost macOS capacity.
The seven Linux traces include Android and exclude setup and the planner.

| Linux observation | Detached proof | Signed result |
| --- | ---: | ---: |
| Wall seconds across traces | 1,203 | 931 |
| Runner seconds | 6,615 | 2,899 |
| Registry starts | 27,508 | 7,347 |
| Upload and publication starts | 23,967 | 4,894 |
| Linux tests trace seconds | 1,153 | 543 |
| Linux tests seconds after last action | 315 | 2.6 |
| ThreadSanitizer seconds after last action | 429 | 1.3 |
| Summed slot wait seconds | 21,401 | 44,108 |
| Summed publication prerequisite wait seconds | 220,127 | 11,640 |

### Android chain

For a fresh runner, build `android.project` with a verified Android
Skia prebuilt. Compare the keys and run records after editing
`AndroidRenderEngine.swift`. The host and project must rebuild while
`android.bindings` and `android.generator` stay reusable. A JNI edit must
reach bindings without rebuilding the generator. Swift Java pin changes
reach the generator. Verify that host and framework recipe changes leave
both JNI tasks reusable. Compare the output digest before attributing a downstream
rebuild to a key change. On the declared Linux baseline reproduce the chain with
`collider build android.generator android.bindings android.host android.project --reproduce --await 1m`.
Check that the bindings archive contains no Linux executables or local
paths, and that Gradle packages the runtime and generated wrappers.
Check the generator archive in another checkout for identical bytes and
exercise the extracted command, its SwiftExtract resource bundle and its
macro by building the bindings there.

The chain builds in [roots](#linux-environment-replacement) now, and a
[clean host](#fresh-linux-host) reproduced its four tasks to the stored
bytes. Three findings shaped it:

- **The generator is a task of its own.** Built inside the host's Swift
  package it took 10 to 14 minutes of each Android job. Split out, the
  generator and the bindings stay reusable across host and framework
  edits.
- **Paths.** Pass `-file-compilation-dir` to the Swift driver: a
  frontend-only override precedes the driver's own value and has no
  effect, and two inlined C++ header names then named the checkout. Remap
  paths in both languages, disable incremental LLVM hashes and omit Clang
  module breadcrumbs.
- **Staging.** Preserve identical files in the staged package and replace
  only changed inputs. Restaging everything recompiled 24 units with
  unchanged inputs.

For a cold breakdown of the host's Swift Build, inspect
`XCBuildData/build.db` under
`.nucleus/swiftpm/android-arm64/out/Intermediates.noindex` after the
command exits. Join `rule_results.key_id` to `key_names.id` and sum
`end - start` for the Swift driver's job records, separating Linux host
tools from destination compiles. The sums overlap.

### Swift test compilation

Test sources compile in batches without optimization, and the libraries
they load keep `-O`. On a workstation the UI suite's compile fell from
80.9 s to 40.5 s, and its run took 5.5 s before and 5.6 s after. Hosted compile
actions, before and after:

| Suite | Earlier | Batched with `-Onone` |
| --- | ---: | ---: |
| Linux UI | 187.7 s | 156.2 s |
| Linux compositor Wayland runtime | 166.8 s | 65.5 s |
| Linux compositor renderer | 110.4 s | 44.5 s |
| Linux text editing | 5.1 s | 6.6 s |
| macOS UI | 296.7 s | 91.0 s |

Keep release optimization for tests whose own code participates in the
measurement. With `-Onone` the Apple allocation hook reentered Swift
metadata lookup, and the range iterator allocated once per encoded
command. The Linux motion fixture spent more than 90 ms scanning a
single capture. Running those suites with `-O` restored the allocation
contract and frame sampling. Check motion geometry and submission in
the tests and measure [cadence](../graphics/render-benchmarking.md#window-motion-cadence)
separately.

## Hosted job selection

Every hosted task runs in exactly one job. Read a run's traces for a task
and key that two jobs executed, and revisit the assignment if one appears.
The plan derives keys from the declared toolchains, so `collider ci jobs`
on a host that lacks them selects what the hosted plan selects, and a warm
revision selects no job. Compare a Mac job's creation and start times
before changing workflow dependencies: an `xcode-27` job usually starts
within seconds, and some have waited five to ten minutes for a runner.

[Run 50276882736](https://github.com/nucleus-os/nucleus/actions/runs/50276882736)
at `752d4c74` changed the lane recipe and the benchmark programs, so it
ran every lane again and built only those programs. Its plan named five
product jobs, `linux-x86_64-tests`, `macos-arm64` and the three
sanitizers, and no measurement. `test.benchmark-budgets` ran in the tests
job beside the programs it starts: the core program took 13.8 s and the
Linux program 0.3 s. No release input changed, so both `reproduce-ROLE`
outputs were empty and both reproduction jobs were skipped. The first
attempt ended 6m55s after it was created.

That attempt failed once. The eleven AddressSanitizer lanes became
runnable together, and with three other sanitized suites running beside
it `sanitize.address.compositor-wayland-lifetime` failed
`pendingKeymapRequiresOriginalAuthority` in its `unchanged` case: the
display still reported pending storage when the
[test peer](../../desktop/compositor/Tests/Support/WaylandTestSupport/WaylandWirePeer.swift)'s
three-second pump ended. The case's next expectation held, so the keymap
had been installed: the file job had delivered its result and only its
charge was still counted. The second attempt ran that lane alone from
the same programs and passed. This is the
[open failure](#open) of the same test, now without a revocation. A
change to the lane recipe alone starts every lane of a job at once, with
nothing left to compile between them, which is where a result that
depends on which thread finishes last shows first.

### Hosted check selection

The [Linguist and documentation push](https://github.com/nucleus-os/nucleus/actions/runs/49005857499)
finished in 3m34s. The product matrix was empty. Planning, hygiene and
both Collider jobs ran. Use this and a [warm Wayland test edit](https://github.com/nucleus-os/nucleus/actions/runs/48951321663),
which selected only the Linux tests and AddressSanitizer jobs, as
controls for [contributor CI](contributor-ci-plan.md#select-collider-and-hygiene-checks-by-input).
Neither observation establishes the time a selective run would save.

The [maintainer fork](https://github.com/nucleus-os/nucleus/pull/2)
used standard hosted runners with attempt-local products. Compare the
merge commit's tree with the protected baseline. The following times
are seconds from creation to completion, the sum of job durations and
the planning job's duration. Durations include setup. The projections
are observational. All role and hygiene checks ran.

| Successful control | Projected checks and product work | Elapsed | Job sum | Plan |
| --- | --- | ---: | ---: | ---: |
| [Initial fork](https://github.com/nucleus-os/nucleus/actions/runs/49179388862) on `fdd0640f` | All checks without a verified baseline, six product jobs | 821 | 2,536 | 39 |
| [Protected policy change](https://github.com/nucleus-os/nucleus/actions/runs/49182045639) | All eleven checks against `4feb2a22`, no products | 200 | 360 | 48 |
| [Fork after the base changed](https://github.com/nucleus-os/nucleus/actions/runs/49182460443) | Linguist comment only against `d73e12d5`, eleven reusable checks, no products | 103 | 265 | 33 |
| [Fork Swift leaf](https://github.com/nucleus-os/nucleus/actions/runs/49182812479) | Both catalog suites, Swift and docs against `d73e12d5`, Linux tests and AddressSanitizer | 804 | 593 | 26 |

The two Linux jobs on the leaf edit resolved 41 hits and ran eight
tasks. They compiled, linked and tested WaylandWireTests in each
configuration and ran the baseline and current libwayland lanes.
The Mac runner started 609s after workflow creation and ran for 195s.
Keep queue time separate from the cost of the checks. The planner
and the three check jobs on the Linguist control started within 3s
of workflow creation.

Seed failures locally in an isolated checkout. On both roles, separately
inject a failing expectation in the isolated planner and the real catalog
tests. Run both packages with the race detector. Corrupt a role key and
run `collider setup` from `collider/cmd`. For hygiene, introduce Swift
spacing, unformatted Go, stale generated skill text, a shell syntax
error and a broken documentation link. Run all five sections. Restore
the checkout and rerun the clean checks. Both roles rejected the two
expectations and the invalid role input. Every hygiene section reported
its own failure. These local controls exercise detection. They do not
measure a workflow that omits jobs.

### Matched check timings

The maintainer fork ran each arm on separate standard runners at the
same revision with read-only repository access. Run the full race suite
and the catalog package separately with `-count=1`. Check the launcher
from `collider/cmd` on every allocated role. Run full hygiene, Swift
and docs together, and Go, skills and docs together. Include the Swift
install where needed. Reuse the Go build cache on warm attempts.
These trials compare check costs. They have no product or planning
jobs and cannot supply protected coverage.

Each pair gives the full checks followed by the Swift edit selection
in seconds. Start is the last runner start relative to the attempt.
Setup sums cache restore and launcher durations. Elapsed includes
queue time. The last column is the separate Go hygiene job.

| Attempt | Start | Setup | Summed jobs | Elapsed | Go hygiene |
| --- | ---: | ---: | ---: | ---: | ---: |
| [Cold](https://github.com/maddythewisp/nucleus/actions/runs/49191340144/attempts/1) | 28 / 16 | 71 / 55 | 491 / 290 | 300 / 165 | 68 |
| [Warm](https://github.com/maddythewisp/nucleus/actions/runs/49191340144/attempts/2) | 15 / 11 | 53 / 53 | 308 / 236 | 186 / 166 | 35 |
| [Shared snapshot, warm](https://github.com/maddythewisp/nucleus/actions/runs/49192199118/attempts/1) | 5 / 6 | 54 / 31 | 241 / 129 | 112 / 59 | 32 |
| [Shared snapshot, repeat](https://github.com/maddythewisp/nucleus/actions/runs/49192199118/attempts/2) | 6 / 8 | 49 / 57 | 242 / 200 | 116 / 121 | 30 |

All 28 jobs passed. The independent repeat reads a fresh snapshot.
The Mac full race step took 110s on the first warm control and 52s
and 56s with the shared snapshot. Runner variation limits attribution.
Selection saved 112 and 42 runner seconds in the last pair. Elapsed
time fell by 53s then rose by 5s. Waiting for the 26–48s plans in
the controls above can consume the saving before a check even starts.
Keep independent starts and the complete checks. Repeat with actual
dispatch before relying on the projections for an omission.

### Selection controls

On 2026-12-14 UTC, `actions/permissions/fork-pr-contributor-approval`
reported `all_external_contributors` for this repository. The only
fork pull request, [#2](https://github.com/nucleus-os/nucleus/pull/2),
reported `MEMBER`. Recheck author association and an actual approval
before counting an external trial. The organization and repository
runner lists were empty. The sole organization runner group was
`Default`, with public repositories excluded. The hosted runner
management endpoint reported that this organization does not support
that facility. This inventory establishes the absence of a larger
runner group. Test restrictions before adding one.

| Trial | Required outcome |
| --- | --- |
| Unchanged inputs or a verified Linguist-only edit | Plan products and omit redundant checks with matching evidence. A checkout-affecting attribute change invalidates every affected check. |
| Swift leaf edit, source removal or rename | Run affected hygiene, catalog checks and product lanes. Preserve independent Go and launcher results. Check documentation links to removed targets. |
| Go source, test fixture, module or launcher change | Run affected race and launcher checks on both roles and every affected hygiene section, even with no product work. |
| Role pin, setup script or formatter configuration change | Exercise every affected role or section in full. Verify unrelated checks remain reusable. |
| Workflow or selection rule change, unknown scope or missing baseline | Run the full check set on both roles and whole-tree hygiene. |
| Failed or cancelled push followed by an unrelated edit, or a changed pull request base | Recover outstanding checks against the last verified inputs. Reject evidence supplied by the pull request. |

Run selection alongside the full checks first. Seed a failure for each
check and verify the selected run would expose it. Include a cold run,
a warm push and a pull request with a changing base. Repeat on an approved
fork in [contributor CI Phase 1](contributor-ci-plan.md#phase-1-check-every-pull-request-on-hosted-runners).
Compare role starts,
queue and setup time, runner minutes, planner overhead and end-to-end
duration on matched repetitions. Retain selection reasons, missed work
and unnecessary work separately. Repeat this matrix before enabling
omissions or changing selection policy.

### Availability selection

[Hosted availability](ci-architecture.md#hosted-availability) changes what a
run schedules and no key. Suspend a target or a role in a working copy of
[`collider/hosted-availability.json`](../../collider/hosted-availability.json)
and run `collider ci jobs`. Every key the empty policy also derives is
equal. Only the suspended work leaves `jobs`, `reproduce` and `sweep`, and
each remaining job finds every input in a job or in the store. `coverage`
accounts for every hosted task as selected, suspended or blocked, and a
blocked task names the path to its missing producer. An entry the policy
cannot act on exactly fails the command before it plans. The tests in
`collider/internal/cijobs` hold cold, partial and full stores, a shared
prerequisite, each invalid policy, a cycle behind a suspension and every
single suspension of the real catalog.

With nothing suspended the selection matched the division it replaced over
254 store states of the release and debug catalogs: cold, full, and 5 to 95
percent held at random or as a prefix. Jobs, sweep jobs and reproduction
jobs were identical in all 762 comparisons. Each single suspension of the
cold release catalog blocked nothing:

| Suspension | Selected | Suspended | Jobs |
| --- | ---: | ---: | --- |
| None | 1,650 | 0 | Eight Linux jobs and one macOS job of 302 tasks |
| macOS role | 1,348 | 302 | The eight Linux jobs, unchanged |
| Linux role | 305 | 1,345 | One macOS job of 305 tasks, with the portable work |
| `linux-x86_64` | 356 | 1,294 | macOS, Android, and 103 Linux tasks: shared work, Wasm, and 51 suspended Linux tasks they read |
| `macos-arm64` | 1,350 | 300 | The eight Linux jobs and two shared tasks on the Mac |
| `android-arm64` | 1,645 | 5 | No Android job |
| `wasm32-unknown-wasip1` | 1,606 | 44 | 573 of 617 tasks in the Linux tests job |

On the tree after `fab05250` the empty policy selected all 1,650 hosted
tasks against the protected store. A trial policy suspending the macOS role
and `android-arm64` left 1,343 selected, 302 and 5 suspended, none blocked,
no build or reproduction job, and seven Linux sweep jobs without the Android
or macOS ones. All 1,505 keys the empty policy derived were unchanged. A
hosted macOS job published between the plans, which added keys and changed
none. Removing an entry's condition for resuming failed the command with
that entry named. Repeat after changing scopes, the policy format or the
selection.

### Availability scheduling

Every hosted job follows the [plan's selection](ci-architecture.md#hosted-availability).
Exercise a change to the workflows, the plan's outputs or the hold rule on
protected pushes and on a pull request, one policy entry at a time, with an
owner that names the exercise, and remove the entry afterwards. A policy
edit changes no key, so each run is as warm as the store.

| Policy or event | Read from the run |
| --- | --- |
| Suspend the macOS role | No macOS job starts. Linux preparation, `hygiene`, `collider (ubuntu-26.04)` and every Linux product job with work run. `sdk-bundle` is skipped. The run succeeds with the partial coverage warning. |
| Suspend `android-arm64` | Both roles keep their checks and no job names an Android task except a host tool another target reads. |
| Suspend `linux-x86_64` | Ubuntu still prepares the role and runs `hygiene`, `collider (ubuntu-26.04)`, Android, Wasm and the shared tasks. `sdk-bundle` is skipped. |
| A product no available role produces | The plan lists each dependent task as blocked with the path to the producer, and the independent jobs finish. |
| A check fails under a suspension | The run fails, and the outcome names the job beside the suspension. |
| Remove the entry | The next plan selects every hosted task. Misses are scheduled, and the plan's `reproduce-ROLE` outputs name what the releases read without a reproduction record, even when no product job runs. |

Read each attempt's `hosted-outcome` artifact: the suspensions, the
selected, suspended and blocked counts, the held releases, each job's
result and `complete`. Only a run with nothing suspended, nothing held and
every job successful is complete. Dispatch the
[probe](../../.github/workflows/probe.yml) during a role suspension and read
whether the runner prepared the declared toolchain. Dispatch the
[sweep](../../.github/workflows/reproduce.yml) under a suspension and with
none: the suspended role has no job, a held release has no fetch job, and
with none each role's fetch job records the same key, manifest and output
digest for `sdk.release` and executes nothing.

A reproduction record follows one product. After a protected reproduction
job passes, `collider ci jobs` at the same revision names nothing to
reproduce on that role.
Changing an input of a released task names that task and its consumers
again, and a product published by a run that stopped before reproducing it
is named by the next plan.

A reproduction job runs beside the product jobs that build what it
repeats. The [planner test](../../collider/internal/plan/resolve_test.go)
holds its rules against a store that publishes a product only after the
reproduction has executed its task: equal bytes are recorded as
reproduced, other bytes fail that task and keep both copies while its
consumers repeat against the published product, a product no job
publishes within the wait fails the task and blocks its consumers, and
without a wait a missing product is refused before anything executes. On
a protected run that rebuilds a release input, read the reproduction
job's start against its role's product jobs, and in its run record the
`await` span each repeated task spent between its execution and its
comparison: the job should end with the last publication it read, not
after a second build. A reproduction whose role's builders have no runner
yet waits out its limit on a runner of its own; read that case from the
same spans before changing the limit.

The matrix ran on protected main after `5a112801`, one entry at a time,
with a pull request for the failing check:

| Policy or event | Run | Read |
| --- | --- | --- |
| None, the landing | [50000586812](https://github.com/nucleus-os/nucleus/actions/runs/50000586812) | 1,650 selected. The hosted Mac drew an image without the declared Xcode and `macos-arm64` failed, with nothing suspended: a failure. |
| macOS role | [50001927629](https://github.com/nucleus-os/nucleus/actions/runs/50001927629) | 1,348 selected, 302 suspended, none blocked, `sdk.release` held. No macOS job started, the Linux role's checks ran and the run succeeded with the warning. |
| A seeded Collider test failure under that suspension | [50002009558](https://github.com/nucleus-os/nucleus/actions/runs/50002009558), pull request 3 | `collider (ubuntu-26.04)` and the run failed. The outcome names the job beside the suspension. |
| `android-arm64` | [50004509852](https://github.com/nucleus-os/nucleus/actions/runs/50004509852) | 1,645 selected, 5 suspended, nothing held. Both roles ran their checks and no job named an Android task. Two Linux tests and the Mac image failed the run on their own. |
| `linux-x86_64` | [50005936927](https://github.com/nucleus-os/nucleus/actions/runs/50005936927) | 356 selected, 1,294 suspended, `sdk.release` held. Ubuntu prepared the role and ran `hygiene`, the Collider check and Android, the Mac built its misses, and the run succeeded. |
| Entry removed | [50008747157](https://github.com/nucleus-os/nucleus/actions/runs/50008747157) | 1,650 selected, nothing held. The plan scheduled exactly the five outstanding misses and named 87 Linux and 88 macOS release products without a reproduction record. |

No single suspension of the catalog blocks a task, so the tests in
`collider/internal/cijobs` hold the blocked row. Two
[probe](https://github.com/nucleus-os/nucleus/actions/runs/50003079466)
dispatches under the macOS suspension drew the image without the declared
Xcode and reported the role unprepared from a passing job. The
[sweep](https://github.com/nucleus-os/nucleus/actions/runs/50003075046)
dispatched under it planned eight Linux jobs, no macOS job and no fetch job.

[Run 50016215382](https://github.com/nucleus-os/nucleus/actions/runs/50016215382)
signed the first protected reproductions: under a `linux-x86_64`
suspension every product job passed, and `reproduce-macos-arm64` repeated
85 products alike and recorded each. The plan at that revision then named
none of them. With the entry removed it named 88 Linux products and four
macOS ones that only `sdk.release` reads, and none of the 85. Once the
release had a product, an unsuspended sweep
[fetched it on both roles](#fresh-release-fetch).

## Revision isolation

Five cancelled jobs began Android host key `8fd6c07f35e4` without
recording completion. Of 76 completed products in the
[Linux tests job](https://github.com/nucleus-os/nucleus/actions/runs/48923034179),
67 appeared as verified hits in [its successor](https://github.com/nucleus-os/nucleus/actions/runs/48923646024).
Count completed reuse separately from abandoned starts. Missing end
events leave the remaining cost unknown.

The [workflow](../../.github/workflows/ci.yml) cancels the old producer
and has no durable claim or fencing service. Keep unfinished work
isolated until the [ownership requirements](ci-architecture.md#events-and-trust)
can be met. Reopen only for measured repeated work. Compare matched
push bursts, identical and changed keys, cancellation on either side
of publication, owner death, expiry, duplicate completion, unavailable
coordination, corrupt results and untrusted forks. Require one healthy
producer per key, bounded recovery, independent revision results and
less total work without wider permissions.

A cancelled job still uploads the record of the run it interrupted.
[Run 49480942781](https://github.com/nucleus-os/nucleus/actions/runs/49480942781)
was cancelled while its five product jobs executed. The Linux tests
job's `collider-runs` artifact held the run's trace, plan, results and
task logs. `collider report` reads that directory as an interrupted run:
one task executed, 103 were hits, and 177 spans never ended.

## Hosts that differ from their role

A host whose toolchains differ from its role builds under keys of its
own and publishes nothing. When the role declared Xcode 27.2, a Mac
with Xcode 27.3 built the [whole Mac selection](#mac-link-relocation)
and passed its lanes under observed keys. On that host
`collider build --reproduce vulkan.generate` stopped before execution.

```text
vulkan.generate failed: this host differs from collider/roles.json, so its results cannot be published or compared:
  swift: declared Xcode 27.2 (27B52), this host has Xcode 27.3 (27C5035i)
```

Publication takes the same refusal, which the planner's tests hold. A Mac
differs from its role when it holds no Xcode of the declared version and
build, or when its system volume is not sealed. One that keeps the
declared Xcode beside others derives the declared keys whichever it
selects. A
Linux host differs from its role only in the host packages a task names
when it runs on the host itself: an Ubuntu 26.10 host whose packages are
newer than the declared ones builds every task that runs in a root under
the declared keys, and runs the SDK consumer check and the device lanes
under its own. `collider setup` lists each fact as declared and as the host
has it: a package declared by its upstream version matches every Debian
revision of that version.

The hosted `xcode-27` image rolls a new Xcode out over days, and a job
lands on the old image or the new one until it has. Image `20261216.0451`
installs Xcode 27.3 build `27C47` and image `20261123.0387` stops at 27.2
build `27B52`. In [run 50012917907](https://github.com/nucleus-os/nucleus/actions/runs/50012917907)
on 2026-12-17 the macOS Collider check landed on the older one and could
not select 27.3, so the role declared `macos-26` and Xcode 27.2 again
while the rollout lasted. The last job on the older image started at
10:56 UTC that day, and the 22 Mac jobs read after it all ran the newer
one. Read the image from the `Runner Image` lines of a role's recent jobs
before declaring an Xcode the image has just gained.

The role declares `macos-27` and Xcode 27.3 build `27C47`: the system the
`xcode-27` image runs, and the Xcode that image and the developers' Mac
both select. Planned against the store, the declaration left all 1,349
Linux, Android, Wasm and portable keys unchanged and changed every one of
the 303 macOS tasks. The 30 that read sources alone derived new keys on a
Linux host, and the 273 that consume them have none until a Mac builds
those. [Run 50226981673](https://github.com/nucleus-os/nucleus/actions/runs/50226981673)
built all 303 on image `20261216.0451.1`, and a second runner of that image
rebuilt them to the same bytes. A developer's Mac with the same Xcode
[matched 191 of them](#macos-environment-baseline).

### Fresh Linux host

A host that holds the role's declared packages and nothing else of the
role derives the hosted keys, fetches the hosted products and rebuilds
them to the stored bytes. Check it where only the base system is
installed, after a change to the role's host packages, the launcher or
setup.

1. Start Ubuntu 26.04 from its base image. A container serves when it runs
   privileged: bubblewrap cannot create its namespaces in an unprivileged
   one. Mount the checkout as a copy-on-write layer and keep `.nucleus` and
   the account's cache on a disk, because the trees extract to 9.5 GiB.
2. Install what the launcher starts and follow the fresh-clone path as an
   unprivileged account: `tools/collider setup --install`, which installs
   no compiler and no toolchain. Read every fact `collider setup` then
   reports.
3. Plan every task the Linux role hosts with `--expect-keys` against the
   keys `collider ci jobs` wrote, and [fetch a release](#fresh-release-fetch)
   by its key alone.
4. Run `collider build --reproduce` over what the Linux release reads, the
   Android chain, an isolated test lane, a browser check and the Tracy
   receivers. A reproduction repeats the closure of what it names and
   compares each output with the stored one. Build the SDK consumer check,
   which runs on the host.
5. Reduce each difference to one input. The run keeps both outputs under
   `differences/`. Compare their ELF sections, notes and DWARF strings,
   change the one input they name and reproduce again.

To record what a build reads, run the reproduction under
`strace -f -z` for `execve`, `openat`, process creation and `socket`.
Attribute each path to the program that opened it and each path under the
system directories to its package through dpkg's file lists. Run the
AddressSanitizer lanes apart: LeakSanitizer aborts under a tracer.

On 2026-12-17 at `58b7d558` the base image held 87 packages. The launcher
needed `git`, `curl`, CA certificates and `shasum`, which Perl supplies,
before its first step: 39 packages with `sudo` for the account. It then
downloaded the pinned Go and built Collider with no C compiler installed.
`setup --install` took 2 m 11 s and installed 312 packages from 203 MB of
archives into 863 MB, where the role before the
[Linux environment](collider-architecture.md#linux-environment) installed
492 from 493 MB into 2,125 MB. The host then held 438 packages and no
compiler driver, Swift toolchain, JDK or Node.

| Check | Result |
| --- | --- |
| Setup | Every declared package matched its version. Two facts differed, both the container's: it runs no user service manager, and the test seat's installer found no udev, which ended `setup --install` with a failure after everything else was in place. |
| Plan | The host derived the hosted key of each of the 1,346 tasks the hosted Linux jobs run, every one a hit, in 5 s. |
| Fetch | `sdk.package.linux` under key `392770cb59af…` resolved 88 hits and executed nothing. Its manifest is `sha256:a30b2463a108…` and its output `sha256:e2563e993f09…`, 91,133,952 bytes in 3.7 s. |
| Reproduction | 119 of 120 tasks matched the stored outputs in 7 m 22 s, from an empty account that assembled thirteen trees from their origins: 88 framework tasks, both Skia prebuilts, CEF, Slang, the Tracy receivers, six Wasm tasks, the four Android tasks, the four package sources, the Wayland and C++ interoperability generators, five SDK tasks, `test.HeadlessFoundationTests` and `test.wasm-foundation`. `android.project.verify` took 28.5 s. |
| The SDK consumer check | Failed. The Swift tree's `swift` loads `libncurses.so.6` from the host, and no declared package installed it. |

The consumer check runs on the host as an application developer's build
does, and it named only the packages the SDK's README lists. What the
stock toolchain itself asks of a host reached a hosted runner through its
image and this host through other packages' dependencies: curl's library
through the launcher's `curl`, SQLite's through Kitty's Python and the XML
library through a development package. `e8556bd0` declares the eight
packages in the role and names them in the check. On a second base image
at that revision setup installed them, each of the role's 31 packages
matched, and the check resolved its package, built it and ran its three
clients in 1 m 23 s.

A container holds no user service manager, seat or kernel module, so the
suite that starts sessions and the device lanes stay with a host that has
them.

Before the environment the same check found three inputs that no key
named, and the roots removed each:

- **The toolchain's directory.** A line table named the directory the
  Swift toolchain was installed in, so an installation elsewhere wrote
  other bytes under the same key. The toolchain is a tree at one path.
- **Ubuntu's architecture variant.** The hosted image installed the
  `amd64v3` variant of each package under the version the `amd64` one
  carries, and its start files marked every linked executable as needing
  x86-64-v3. The [processor](#linux-processor) is declared.
- **ICU's development headers.** The text backend compiled only where
  `libicu-dev` happened to be installed. Skia's own ICU headers are
  compiled against and exported.

### Linux environment replacement

The [root](collider-architecture.md#linux-environment) is the only Linux
build path. Repeat these checks after a change to a tree, an environment,
the role's host packages or a recipe that builds a root.

1. Run Collider's tests. The [invalidation matrix](#invalidation-matrix)
   holds the reach of a host package, of each tree and of the mount policy
   on its fixture product and on the real catalog. The environment's tests
   hold what a host does with a tree that is missing, that differs from the
   lock or that no longer holds its bytes. The [compiler reproduction](#linux-compiler-reproduction)
   builds in roots from three cold accounts.
2. Run `collider setup` and read each capability and each host package
   against the role.
3. On a host whose packages differ from the role's, build every task the
   hosted Linux jobs run, as `collider ci jobs` names them, without the
   benchmark lanes. Every task resolves under the declared key but the
   ones that name a host package.
4. Plan the benchmark and device lanes and read why each runs under the
   key it does.
5. Read a hosted run for the restoration of the fetched files, the Android
   job's Gradle action and the disk each Linux job leaves free, which its
   last step reports.

On 2026-12-17 the workstation ran Ubuntu 26.10 on 32 cores. Ten of the
role's 22 host packages differed there, and none of the host's Swift
toolchain, NDK or JDK entered a build. Another track's builds and the
desktop's applications shared it.

| Check | Result |
| --- | --- |
| Collider's tests | 45 packages passed. The reproduction agreed on 60 keys and output digests. |
| Setup | The four capabilities held: bubblewrap 0.12.0, user namespaces, bubblewrap's AppArmor profile and the user service manager. |
| `collider environment verify` | Assembled the sixteen trees from fetched files in 45 s, matched each with the lock and with the copy the account held, and left no tree in scratch. |
| The hosted Linux selection | Runs `20261218T004737.050Z-974102886` and `20261218T005209.615Z-2633516148` resolved the 1,346 tasks and all passed, 1,343 executed in them and three reused from a run of the same keys before them: 1,182 framework tasks, the 84 test lanes, the 18 sanitizer lanes, 34 Wasm tasks, both Skia prebuilts, CEF, Slang, the Tracy receivers, the Wayland, Android and SDK tasks and the runtime images. `sdk.consumer.linux-x86_64` alone ran under the host's own key. |
| Wall | 2 m 49 s for the test lanes' 558 tasks and 5 m 44 s for the other 785, from an account that held the trees. |
| `android.project` | 39.8 s, from an empty Gradle home against the Maven tree. |
| The benchmark lanes | `benchmark.core` plans under the declared key. `benchmark.wayland` plans under the host's, for `libinput10` and `libseat1`. |
| A linked executable | `x86-64-baseline`, where a hosted build once required `x86-64-v3`. The [declared processor](#linux-processor) replaced both. |
| The account | 38,160,646,144 of its 45,097,156,608 bytes, 11 GB of them trees, a superseded one included. |

The lanes had not run in a root before, and two inputs surfaced. An
isolated test found no `libfontconfig.so.1`: the test root held the
services and drivers a test starts and none of the libraries its program
links, which the host had supplied. `TestRun` now layers the native tree,
and `TestEveryRootLayersTheTreesItsLayersAreOver` holds every environment
to the trees its layers are declared over. `benchmark.wayland` runs on the
host and loads libinput, libseat and five XCB libraries, which a hosted
runner held only while the role installed every development package. The
role declares them and the lane names them.

The files the trees are assembled from are 3,079 MiB: 706 MiB of packages,
the 1,071 MiB toolchain, the 704 MiB NDK, 127 MiB of Android platform and
build tools, Gradle's 134 MiB and the Maven repository's 337 MiB. The
sixteen trees extract to 9.5 GiB, the toolchain 3,591 MiB and the NDK
2,239 MiB of it. A host that has assembled a tree holds it once.

[Run 50200751203](https://github.com/nucleus-os/nucleus/actions/runs/50200751203)
at `40c62af9` was the first hosted run to read the trees, and every Linux
key had changed, so it rebuilt the role.

| Measure | Hosted | Before the environment |
| --- | --- | --- |
| Preparation on a miss | 3 m 08 s. `collider environment verify` fetched every file from its origin and matched sixteen trees with the lock in 2 m 27 s. | |
| The role's caches | 3,009,216,330 bytes of fetched files and 50,369,114 bytes of host packages | 1,189,452,898 bytes |
| Restoration in a job | 50 s: 33 s for the fetched files, 2 s for the packages and 15 s to activate them | 74 s, 38 s of it restoring |
| `android.project.verify` | 1 m 00 s from an empty Gradle home, offline | 71.8 s and 93.7 s in two earlier runs, with a workflow cache of Gradle's home that no key named |
| Assembling all sixteen trees | 64 s, before the Collider check's tests | |
| Free disk after a job, of 145 GB | 73 GB after the Android job, which held 7.5 GB of trees. 74 GB with every tree, 77 GB after the build job and 81 GB after Tracy's. | |
| Jobs | The build job took 20 m 35 s, the test lanes 17 m 41 s, the sanitizers 14 m 33 s to 15 m 56 s, Android 11 m 31 s, the benchmarks 7 m 28 s and Tracy 3 m 19 s. | |

Check a lane that runs on the host for the programs it starts and the
files it reads there, not only for the libraries its program loads. The
[clean host](#fresh-linux-host) found a third such input, the libraries
the consumer check's toolchain loads.

The Ubuntu 26.10 workstation then resolved that revision by fetch alone.
It holds 3,441 packages, and 19 of the role's 31 host packages differ
there.

| Check | Result |
| --- | --- |
| Plan | From an empty cache it derived each of the 1,346 hosted Linux keys and found every product in the store, in 7 s. |
| `collider environment verify` | Sixteen trees assembled from their fetched files and matched with the lock in 41 s. |
| [Fetch](#fresh-release-fetch) | `sdk.release` under key `757734b3db86…` resolved 177 hits and executed nothing: manifest `sha256:5ce5af69d7e5…`, output `sha256:9ef6d42acf08…`, 115,299,840 bytes in 3.0 s. `sdk.package.linux` gave the output the clean host fetched. |
| Reproduction | The clean host's selection without the consumer check: 119 of 119 tasks matched the stored outputs in 3 m 33 s, from a cache that held the fetched files alone. Every key and output equals the clean Ubuntu 26.04 host's. |

The environment against the limits set before its prototype:

| Measure | Limit | Result |
| --- | --- | --- |
| Keys and output digests | Equal on the declared role and on Ubuntu 26.10 | Equal on a hosted runner, a clean Ubuntu 26.04 and the 26.10 workstation, for every task that names no host package |
| Cold build of the trial selection | Within a tenth of 9.3 s | 31.8 s and 33.6 s in the prototype, of which `android.project` is 30.4 s. `android.project` starts Gradle from an empty home, which the baseline's 6.1 s did not. |
| Warm build | Within a second of 1.1 s | 1.6 s, three times: 22 lookups in the product store and none for a tree |
| Sandbox start | 10 ms | 4.0 to 4.1 ms |
| First acquisition without Android | 1,616 MB | 1,390 MB for the framework builds and their isolated tests: 267 MB in the five package trees they read and the 1,123 MB toolchain. A clean host adds 203 MB of host packages. The other six package trees are 474 MB, each fetched when a task first reads it. |
| Hosted restoration for a job | 1,189,452,898 bytes and 74 s | 3,059,585,444 bytes and 50 s |
| Extracted trees | 10.2 GB | 9.5 GiB, which is 10.2 GB, for sixteen trees where the limit counted fourteen |
| Budgets | The account budget rises by the trees' extracted size | 10 GiB on Linux. A checkout holds no copy of a tree. |

The Windows Dispatch products were not built: no host here holds a Windows
SDK.

### Linux environment updates

A change to what a Linux build reads is a change to a pin. Review it as a
dependency update.

| Pin | Change |
| --- | --- |
| The Ubuntu snapshot, a tree's packages or its layering | Edit `collider/toolchain/linux-environment.json`: the `archive` date for newer versions, a tree's `packages`, `over`, `links` or `files` for what it holds. |
| The processor | Change `Processor` in `collider/internal/linuxroot/processor.go` and the declaration's `variant` together, by the [processor's rule](collider-architecture.md#linux-processor). Run the [processor's checks](#linux-processor). |
| The Swift toolchain, the Android NDK, platform and build tools, or Gradle | Edit the entry's address and SHA-256 in `collider/toolchain/toolchain-inputs.json`, with the digest its publisher states. |
| The Android project's plugins and dependencies | Change the versions in `platforms/android/gradle/gradle/libs.versions.toml`. Remove `verification-metadata.xml` beside it, so components the project no longer resolves leave it, and run the project's `verifyDebug` online from an empty Gradle home with `--write-verification-metadata sha256`, a JDK 17, the Android SDK and the properties the [`android.project` recipe](../../collider/internal/android/project.go) passes, which name the NDK and an `android.host` product's libraries and Java sources. |

1. Run `collider environment pin` on a Linux host. It writes no lock when
   an index is not signed by the keyring, a package list is not the one
   the signed index records, or an origin serves other bytes than a pin
   names.
2. Read the lock's change: each package with its old and new version, each
   package that entered or left a tree, and each tree whose digest changed.
   Check a new package's terms against the [build inputs](../distribution/source-and-product-licensing.md#build-inputs).
3. Plan the hosted Linux selection and read the reach. A tree's digest
   reaches the tasks whose roots hold it. The runtime tree is in every
   root, so a snapshot that changes one of its packages rebuilds the role.
4. Run the [replacement's checks](#linux-environment-replacement) and push.
   CI's preparation then fetches every file of the new lock from its
   origin and verifies every tree before any job reads one.

Take a security update by moving the snapshot's date. Take first the
packages whose bytes enter a product: the compiler tree's start files and
C++ library, the native tree's static libraries and the font the Web
application distributes. Then take the tools an acquisition step runs with
the network. The rest run offline on declared inputs.

No store retains a pin set's inputs. A pin set assembles while its origins
serve its pins, and restoring the previous one is a revert of the
declaration and the lock. A package the archive has superseded comes from
the dated snapshot, a Maven artifact from the first declared repository
that serves it, and an upstream archive from its one address.

On 2026-12-17 the workstation exercised each case.

| Case | Result |
| --- | --- |
| The snapshot moved from 2026-12-15 to 2026-12-17 | Seven packages changed in two trees: `patch` in the runtime tree, and four of Perl's packages and two of Python's in the tools tree. Fourteen trees kept their digests. Pinning took 60 s. 1,339 of the 1,346 hosted Linux tasks changed key. The seven that kept theirs read no tree. |
| The unchanged declaration pinned again | The same lock, in 39 s. |
| The previous pin set restored | From an empty cache, `collider environment verify` fetched the two trees' 120 packages and matched the lock in 8.3 s. The archive answered 404 for the superseded `patch` and the dated snapshot served it. |
| A declaration edited and not pinned | Nothing refused it: the lock still pinned the old request, and planning reported hits. The lock now records what the declaration asked of the archive, and every task's plan fails with the command to run. |
| A tool pin the lock was not written for | `android.project` alone was refused, naming `environment.gradle`. The tasks beside it planned. |
| A digest no origin serves | Pinning ended on `download does not match` and wrote no lock. |
| A fetched file damaged in the cache | The next verification fetched it again and matched. |
| No network, the fetched files held | Verification passed. |
| No network, nothing held | Verification failed after six attempts at each origin, in 78 s, naming the package and both addresses. |
| Gradle's verification metadata written from nothing | The same file, 320 components, in 1 m 07 s. |

Collider's tests hold the cases no live archive can stage: an index the
keyring did not sign, a package list the signed index does not record, a
Maven artifact no origin serves and an assembly that differs from the
lock.

### Linux processor

Every Linux product needs the [declared processor](collider-architecture.md#linux-processor)
and says so. A product that needs more, or says less, fails its build.
After changing the level, the declaration's variant or a recipe's code
generation:

1. Run `collider environment pin` and read the lock's change. Each pin's
   file names the variant where the archive builds one, and no version
   changes with it.
2. Plan the hosted Linux selection. Every Linux key changes.
3. Build `sdk.consumer.linux-x86_64` and the isolated test lanes on a host
   whose own start files name no level. The framework links, the Skia
   build and the consumer check each read the marks they require.
4. Read one linked program and one library with `readelf -n`, and count
   the level's instructions in a Swift library against the previous
   build's.
5. Build the render benchmarks at both levels and measure them on one
   machine while nothing else builds. One hosted run against another
   differs by more than a level changes.

On 2026-12-18 the workstation moved the level from the baseline to
x86-64-v3 on the snapshot of 2026-12-15. Its processor has AVX2 and no
AVX-512, and its own `libc6-dev` is the baseline's.

| Check | Result |
| --- | --- |
| The pins | 455 of the 538 name the variant's file, 82 an architecture-independent one and one the baseline's: the kernel's headers, which the archive builds once. No version changed. Ten of the sixteen trees changed digest. The five upstream trees and the font kept theirs. Pinning from an empty cache took 5 m 1 s. |
| A Swift library | `libNucleusGeometry.so` holds 550 VEX-encoded instructions where the baseline build held none. |
| A linked program | `x86-64-baseline`, `x86-64-v2` and `x86-64-v3`: the start files' levels and the link's. |
| A linked library | `x86-64-v3`, the link's. Without the link's mark it carried none. |
| Skia | 3,054 of the 3,056 members of its 22 archives carry the mark. The other two are ICU's data table, which holds no code. |
| The SDK's application | The stock toolchain linked `SDKConsumer` on the workstation with GNU ld 2.47. It needs `x86-64-v3`, which only Skia's objects name there. |
| The refusal | A program the linker marked `x86-64-v4` ended with `CPU ISA level is lower than required` and status 127. A program that loads a library marked so ended the same way and named the library. No processor below x86-64-v3 was at hand. |
| LLD | A program LLD 21 linked carried no level, not even the start files'. |
| Keys | Of the 1,343 Linux tasks, 201 resolved to another key and 1,142 wait on a producer that did. 300 of the 302 macOS tasks changed with them, because the same change edited files of the framework and Skia recipes, which their keys cover. The two Vulkan generation tasks kept theirs. |
| Products | The hosted run below published 1,004 Linux products of other bytes and 332 of the same bytes under new keys. On macOS 296 products kept their bytes under new keys, and the consumer check's record alone differs, for the package it names. |
| The workstation's lanes | 67 isolated native test lanes, the consumer check and `android.project` passed, and `collider environment verify` matched the sixteen trees in 1 m 4 s. The GPU, session, Wayland fixture and Wasm lanes did not run there. |
| The hosted run | [Run 50257754500](https://github.com/nucleus-os/nucleus/actions/runs/50257754500) at `172c0ac1` passed on both roles: the builds and tests, the three sanitizers, Android, the headless GPU, loader, Wayland fixture and Wasm lanes the workstation left out, both reproductions and both platform packages. It published SDK `0.33.0`, and an external application resolved it on each role. |
| Lanes that need hardware | `test.gpu-drm` and `test.session-kms` have not run at the level: no hosted runner has their hardware, and the workstation's display was in use. |
| Render benchmarks | Unmeasured on the workstation, where another track was measuring. The hosted records below decide nothing. |

Three inputs surfaced.

| Input | Evidence | Result |
| --- | --- | --- |
| The Swift driver's `-target-cpu` | `unknown target CPU 'x86-64-v3'` from the Clang importer, which takes the name as a processor to tune for. | Swift follows the importer's `-march`, which the compile passes with `-Xcc`. |
| libstdc++'s `std` module with SSE3 | `cyclic dependency in module 'std': std -> _Builtin_intrinsics -> std` in the two Swift modules that import C++ and were built first: `<random>` includes `<pmmintrin.h>`, and Clang's `mm_malloc.h` includes `<stdlib.h>`, which libstdc++ wraps. | The Swift compile names `mm_malloc.h`'s guard, so Swift imports neither `_mm_malloc` nor `_mm_free`. Remove it when a toolchain's `std` module builds with the level alone. |
| Skia's raster pipeline | 1,242 `-Wpsabi` warnings for its 512-bit vectors without `-Wno-psabi`. | The flag stays: the vectors pass between static inline helpers and no call crosses that ABI. |

The hosted `benchmark.core` and `benchmark.linux` lanes ran at the level in
[run 50257754500](https://github.com/nucleus-os/nucleus/actions/runs/50257754500)
and at the baseline in runs 50136122942 and 50200751203. Each records the
median of three iterations of 28 workloads, on a shared runner whose
processor no record names. The table gives geometric means of the ratios of
those medians.

| Workloads | One baseline run to the other | The level to the slower baseline run |
| --- | --- | --- |
| The eight raw pixel conversions | 1.16 | 0.83 |
| The other twenty | 1.32 | 1.02 |

The two baseline runs differ by more than the level does, by one factor
across workloads that share no code, as two runners of different speed do.
Against the slower baseline the icon and medium straight RGBA conversions
took 0.50 and 0.60 of the time and the other six between 0.86 and 1.09.
Fourteen of the other twenty lie between 0.98 and 1.12. Of the six
outside, two reactor workloads took 0.51 and 0.59, the virtualized list
0.87, the two coalescing workloads under a millisecond 1.36 and 1.37, and
`deep-localized-dirty-4096` 1.77, which the faster baseline runner ran
slower than the slower one. No record compares `benchmark.shm` or
`benchmark.wayland`, the lanes that draw through Skia: neither had a
published result at the baseline. These records decide neither condition of
the [processor's rule](collider-architecture.md#linux-processor), and the
[matched measurement](#open) stays open. They are the last a hosted runner
took: two runs at one level that differ by 1.16 and 1.32 judge no change,
so [no hosted job measures](ci-architecture.md#jobs).

### macOS environment baseline

[Hermetic macOS builds](hermetic-macos-builds-plan.md) confines Mac actions
that today run as ordinary processes of the caller. These are the records
it starts from, read on 2026-12-17 at `f3a3c75c`, where both a hosted
runner and a developer's Mac hold the role's Xcode 27.3 build `27C47`.

A developer's Mac repeats what the hosted runner built with
`collider build --reproduce` from an empty `COLLIDER_CACHE`, which rebuilds
each named task from its stored inputs and compares every output with the
stored product:

```sh
COLLIDER_CACHE=/absolute/empty/cache collider build --reproduce --results results.json TASK...
```

Over the 303 tasks of the hosted macOS job, run
`20261218T051010.828Z-2904366495` on a 24-core Mac Studio rebuilt 307 tasks
in 2 minutes 38 seconds and fetched the 84 Linux products they consume.

| Tasks | Result |
| --- | --- |
| 191: every link, public check, lane, package and generated source, the Skia prebuilt, the SDK slice and the documentation | The stored bytes. |
| 116: every task that compiles objects, in the release and shipping configurations | Only `objects` diverged: 264 object files, each differing in `__DWARF` sections alone. |

Their string tables differ in 2,999 strings, which name two host paths.

| Host path | Where it enters | Strings |
| --- | --- | --- |
| Xcode's directory. The runner selects `/Applications/Xcode_27.3.app`, a link to `Xcode_27.3_Release_Candidate.app`, whose name the compilers record. The Mac holds `/Applications/Xcode.app`. | Each unit's `DW_AT_LLVM_sysroot`, and the directory of every SDK header, module and interface its debug information names. | 2,997 |
| The per-user temporary directory under `/var/folders` | The source range a macro expansion nested in another records: the compiler keeps expansion buffers in `swift-generated-sources` there. | 2 |

Hosted reproduction sees neither: every runner of an image holds Xcode at
one path and runs one user. An image that moves the same Xcode build to
another directory changes these bytes under unchanged keys.

The confinement is measured against these limits. The hosted figures are
the steps of [run 50226981673](https://github.com/nucleus-os/nucleus/actions/runs/50226981673)
that built and rebuilt the selection, each on one `xcode-27` runner. The
Mac Studio's are the run above, three warm builds, and 300 starts of
`/usr/bin/true` in each of three trials, at a load average of 4 from the
system's own services. The [prototype's jobs](#macos-confinement)
ran a warm selection and timed a start on hosted runners.

| Measure | Hosted runner | Mac Studio |
| --- | --- | --- |
| Cold selection, built and published | 21 m 55 s | Unmeasured: a developer's Mac publishes nothing. |
| Cold selection, rebuilt and compared | 18 m 49 s | 2 m 37 s. Its 480 actions took 15 m 34 s, 126 compiles among them 7 m 31 s. Resolving the host's toolchain took 34 s over 307 tasks. |
| Warm selection, every task a hit | Unmeasured. With each task cached after a lookup that misses, 35 s. | 6.3 to 6.7 s. Nothing is fetched or run. |
| A program's start | 3.5 to 6.4 ms across two runners, each after a cold build | 2.0 ms alone and 3.0 ms behind `env`. Behind `sandbox-exec` it took 8.3 to 8.5 ms, under a profile that allows everything and under one that denies by default. |

### macOS environment inventory

[Phase 1](hermetic-macos-builds-plan.md#phase-1--inventory-inputs-and-define-the-host-boundary)
gives everything a Mac build touches one owner, and Endpoint Security
names what it touches. As root, from a terminal that holds Full Disk
Access, two loggers record while the selection rebuilds from an empty
`COLLIDER_CACHE`:

```sh
eslogger exec fork exit > processes.json
eslogger open create rename unlink link clone copyfile truncate \
  xpc_connect bootstrap_look_up uipc_connect uipc_bind iokit_open > events.json
sh -c 'exec collider build --reproduce --results results.json "$@"' MARKER TASK...
```

1. Start each logger in a process group of its own. `eslogger` records
   nothing of its own process group, so a build started beside it in one
   script leaves an empty recording.
2. Wait until both recordings hold an event made after the build ended.
   The logger encodes about 12,000 events a second on the Mac Studio and
   queues the rest without loss: its sequence numbers skip only its own
   group's events.
3. Keep the processes that descend from the one whose arguments hold the
   marker. Name each one's action by the `.nucleus/work/<task>` directory
   in its arguments or working directory, which its children inherit, and
   a lane by its program under `.nucleus/trees`. What neither names is
   Collider's own work: its bootstrap, planning, acquisition, host survey
   and stores.
4. Give each path one owner. Then delete the recordings, which hold every
   process's arguments and environment.
5. Record one task of each recipe again with `stat access readlink readdir
   getattrlist chdir` added: the paths a tool asks about without opening
   them.

Endpoint Security reports a question only about a path that exists, and
no TCP connection: a name lookup shows as a connection to the socket of
`mDNSResponder`. It shows the variables a program receives and not the
ones it reads. The profile of Phase 2 denies what the recording could not
show.

On 2026-12-17 the Mac Studio recorded the selection at `f3a3c75c`, two
tasks at a time. It runs macOS 27.3 with one Xcode at
`/Applications/Xcode.app`, Homebrew under `/opt/homebrew` and the Command
Line Tools, and its caller arrived over SSH with no `TMPDIR`. The build
took 6 m 25 s and the recording was complete 9 s later. Its 23,954
processes started 15,744 programs and performed 3,525,312 operations. The
second recording, of 24 tasks and what they consume, held 10.6 million
events and was complete 12 minutes after its build of 2 m 54 s.

| Owner | Build actions | Lanes | Collider outside an action |
| --- | --- | --- | --- |
| Programs started | 11,663 | 17 | 4,064 |
| The selected Xcode | 1,954,166 read | 68 read | 159,922 read |
| The system volume | 103,697 read | 93 read | 324,822 read |
| The Metal Toolchain | 35 read | | |
| The checkout's sources | 11,365 read | | 9,875 read |
| The checkout's Git metadata | 245 read, 19 written | | 7,922 read, 1,521 written |
| Action directories | 322,448 read, 167,398 written | | 81,265 read, 155,018 written |
| Consumed products | 1,913 read | 520 read | 1,249 read |
| Collider's state in the checkout | 120 read | | 2,149 read, 5,051 written |
| The account cache | 14,310 read, 4,186 written | | 2,213 read, 3,030 written |
| `/dev` | 6,817 read, 15,607 written | 34 read, 17 written | 4,675 read, 7,554 written |
| Mach services | 35,772 lookups of 21 | 130 of 12 | 22,790 of 12 |
| The host | 26,440 read, 51,060 written | 116 read, 161 written | 18,438 read, 1,076 written |
| All operations | 2,715,601 | 1,141 | 808,570 |

A build action's programs are Xcode's in 5,925 starts, the system's in
5,720 and 18 others: twelve from its own directory and six package
manifests that SwiftPM compiles into the per-user temporary directory. The
account cache it touches is the Swift module cache its compile leases. No
task runs the Metal compiler, because no module of the repository holds a
`.metal` source: `xcrun`, `xcodebuild` and SwiftPM read the toolchain as
they list toolchains.

Outside an action, Collider started `xcrun` 1,160 times and `xcodebuild`
298 times to resolve the host's toolchain for each task, and `git` 826
times. Its bootstrap reads the pinned Go and Go's caches under the home,
its acquisition reads `~/.gitconfig` and the system's certificates, and its
verification keeps a trust root under `~/.sigstore`. These stay the host's.
The only name lookups in the recording are Collider's own and those of
`git-remote-http`.

Each row below is what a build action reached on the host, with the
decision Phase 2 implements. Counts are opens in the selection, and
questions come from the second recording.

| What the host owns | Reached by | Operations | Decision |
| --- | --- | --- | --- |
| The per-user temporary directory | `docc` stages every archive there. SwiftPM, the Swift driver, `dsymutil`, the linker and the compilers keep temporaries, manifests, locks and macro expansions there. | 16,995 read, 50,803 written | An action's temporary files stay in its own directory. `TMPDIR` moves Clang's and the Swift driver's. On the host Foundation answered the per-user directory under `TMPDIR`, `HOME` and `CFFIXED_USER_HOME` alike, and `docc` stages through it. Inside the [profile](#macos-confinement) Foundation follows `TMPDIR` too. |
| `xcrun_db` in that directory | `xcrun`, `xcodebuild` and the `/usr/bin` shims | 1,960 read, 139 written | Leaves with them: no action runs one. |
| The per-user cache directory | `xcodebuild` keeps its caches there. The compilers that SwiftPM and Vulkan generation start use `clang/ModuleCache`. The consumer check's GPU client writes Metal's shader cache. | 408 read, 92 written | Every compile names a module cache. `xcodebuild`'s leave with it, and the consumer check stays on the host. |
| `~/.CFUserTextEncoding` | Every program that loads CoreFoundation | 4,434 read | A private home. `CFFIXED_USER_HOME` moves Foundation's home and `HOME` does not, so the fixed environment sets both. |
| `~/.swiftpm`, `~/Library/org.swift.swiftpm` and `~/Library/Caches/org.swift.swiftpm` | SwiftPM in `sdk.docs`, `sdk.release-check` and `sdk.consumer`, each of which sets `HOME` to its own directory | 9 read, 26 written | The private home. |
| `~/Library/Android/sdk` | SwiftPM and its build service, which then pass `ANDROID_HOME` to 460 compiler starts | 35 read | The private home. |
| `~/Library/Developer`, `/Library/Developer` and `/Library/Preferences/com.apple.dt.Xcode.plist` | `xcodebuild`, which loads the simulator and device frameworks whatever it is asked | 2,206 read | Leave with `xcodebuild`. |
| The checkout's ancestors | `dsymutil` opens each. Every tool asks about them as it resolves a path. | 247 read, 30,408 asked | Their metadata, and none of their other entries. |
| The checkout's Git metadata | `git`, which SwiftPM starts in a package inside the checkout. It finds the checkout's repository and its submodules' and refreshes their indexes. | 245 read, 19 written | Denied. `GIT_CEILING_DIRECTORIES` names the action's directory. |
| `/var/select/developer_dir` | `xcrun` and the shims | 1,918 asked | Leaves with them. It is the host's Xcode selection. |
| `/var/select/sh` | `/bin/sh`, which ninja starts for each of Skia's 1,767 commands and which starts the shell the link names | 1,776 asked | Allowed. The role's survey requires `/bin/bash`. |
| `/usr/local` | SwiftPM, and compilers started through `xcrun`. When `xcrun` resolves a tool through `xcodebuild` it adds `CPATH=/usr/local/include` and `LIBRARY_PATH=/usr/local/lib`, which 58 Swift and 32 Clang starts received. | 68 asked | Denied. The variables leave with `xcrun`. |
| `/opt`, and the directories of the caller's `PATH` | SwiftPM, its build service and the compilers they start list `/opt`. A recipe that passes the caller's environment asks about its `PATH`. | 11 read, 63 asked | Denied. Nothing passes from the caller. |
| `/etc/passwd` | SwiftPM, its build service and the Swift driver, as they look the account up | 13 read | Denied with the directory service. |
| `/var/db/timezone` and `/etc/localtime` | `git`, `codesign` and gn's Python | 45 read | Denied. The fixed environment sets `TZ=UTC`. |
| `/Library/Preferences/com.apple.networkd.plist` | SwiftPM | 18 read | Denied. |

Three recipes pass the caller's whole environment: Vulkan generation, the
Skia SDK and the CEF check. In them 13 Clang starts, 7 of the Swift
compiler and 7 of the generator received the caller's `PATH`, Homebrew's
variables and the SSH session's. A framework action receives the caller's
`HOME`, `PATH=/usr/bin:/bin`, and `TMPDIR` and `DEVELOPER_DIR` when the
caller sets them. `xcrun` and the shims add `SDKROOT` and `MANPATH` to the
tool they start. No host path reaches a key. Two reach an output, as the
[baseline](#macos-environment-baseline) found: Xcode's directory and the
per-user temporary directory.

These are the system's programs a build action starts.

| Program | Starts | Decision |
| --- | --- | --- |
| The shims `/usr/bin/clang++`, `clang`, `git`, `libtool`, `python3` and `swift`, which resolve Xcode's tool through the host's selection | 1,796 | An action runs the path Collider resolved. Skia's build receives its compilers by path. |
| `/usr/bin/xcrun` | 117 | The same. |
| `/usr/bin/xcodebuild` | 1, and `xcrun` starts it when its cache misses | Collider writes the Skia XCFramework. |
| `/bin/sh` and `/bin/bash` | 1,791 each | Allowed: ninja's commands. |
| `/usr/bin/touch` | 57 | Allowed: ninja's stamps. |
| `/usr/bin/sandbox-exec` | 65 | The compiler starts it around each macro plugin and SwiftPM around each manifest. Both run unsandboxed inside the action's profile. |
| `/usr/bin/codesign`, `derq` and `xcode-select` | 92 | SwiftPM's, in the consumer check and the documentation's symbol build. The second runs inside the [profile](#macos-confinement), which everything SwiftPM starts inherits. |
| `/usr/bin/bsdtar` | 12 | Acquisition, on the host: it unpacks the files of a pinned commit that Collider exports from Git. |

No action needs a Mach service to compile or link: the
[probe](hermetic-macos-builds-plan.md#observations) did both with none.

| Service | Asked by | Decision |
| --- | --- | --- |
| `com.apple.logd`, `com.apple.system.notification_center`, `com.apple.system.opendirectoryd.libinfo` and `.membership` | Every program, as the system library starts: 54,706 lookups in the selection | None. |
| `com.apple.cfprefsd.agent` and `.daemon`, `com.apple.CoreServices.coreservicesd` | The Swift driver, SwiftPM, `docc`, `codesign` and the Vulkan generator | None. `docc` writes the site without one. |
| `com.apple.analyticsd` | The linker and `codesign`, reporting their use | None. |
| The socket `/var/run/syslog` | The compiler's plugin server, once for each macro plugin | None. |
| `com.apple.lsd.mapdb`, `com.apple.SystemConfiguration.configd`, `com.apple.FSEvents`, `com.apple.distributed_notifications`, the simulator, asset and cryptex services, and the `AppleImage4UserClient` device | `xcodebuild` | Leave with it. |
| `com.apple.security.syspolicy`, `com.apple.tccd.system`, `com.apple.windowserver.active` and the GPU's devices | SwiftPM, `codesign` and the GPU client of the consumer check | The consumer check stays on the host. |

Each of the selection's 17 lanes asks for `com.apple.logd`,
`com.apple.system.notification_center` and
`com.apple.system.opendirectoryd.libinfo`, and reads
`~/.CFUserTextEncoding`. Fourteen reach nothing else.

| Lane | Beyond that | Class |
| --- | --- | --- |
| `ResourceOwnershipTests`, `DiagnosticsTests`, `GPUCoreTests`, `TypesTests`, `RenderModelTests`, `TextEditingTests`, `FramePlanningTests`, `HeadlessFoundationTests`, `RenderHostTests`, `RuntimeGraphTests`, `AppTests`, `UIEmbedderTests`, `ApplicationUmbrellaTests` and `MacHostTests` | Nothing. `MacHostTests` loads AppKit and reaches no window server. | Isolated |
| `RendererTests` | Images it writes and reads in the per-user temporary directory | Isolated |
| `UITests` | The font service, preferences and distributed notifications, the time zone, and image fixtures in the per-user temporary directory | Isolated. The suite passes inside the [profile](#macos-confinement) without the font service. |
| `SkiaGraphiteTests` | The GPU through `AGXDeviceUserClient` and `IOSurfaceRootUserClient`, the window server, `com.apple.tccd.system`, the font service, Metal's shader cache in the per-user cache directory and fixtures in the temporary one | Native: it opens a Metal device. A hosted runner supplies one, so the lane declares the device and no Apple GPU family. |
| `GPUMetalTests`, `RendererMetalTests` and `GPUViewportTests` | Declared to need an Apple GPU family, and outside the hosted selection | Native |

Among the action families, `sdk.consumer` builds and runs stock SwiftPM
clients, one of which opens the GPU and the window server: it stays on the
host. The CEF check runs the client it links, which read only its own
directory and the system volume.

On 2026-12-17 a hosted `xcode-27` runner recorded the same selection in
[run 50240617568](https://github.com/nucleus-os/nucleus/actions/runs/50240617568).
Image `20261216.0451.1` runs macOS 27.0.1 on three cores. It holds Xcode
27.0 to 27.3, the Command Line Tools with two SDKs, and Homebrew, whose
`git` comes first on the caller's `PATH`. The host selects Xcode 27.1. The
role's 27.3 arrives as `DEVELOPER_DIR`, a link to
`Xcode_27.3_Release_Candidate.app`, and the caller sets `TMPDIR` to the
per-user directory. The build took 30 m 5 s under the loggers against
18 m 49 s without them, the recording was complete 35 s later and all 303
tasks reproduced. Its 23,028 processes started 14,897 programs and
performed 3,614,479 operations: 2,748,818 by build actions, which started
11,518 programs, 1,079 by the 17 lanes and 864,582 by Collider outside an
action, which started 3,362.

The owners and decisions above hold there. A build action read the
selected Xcode 1,986,846 times and the system volume 101,701 times, and
`docc` staged the same 49,218 files through the per-user temporary
directory. What an action read on the host grew from 26,440 to 68,645 by
what the runner holds and the Mac Studio does not.

| What the runner holds | What reached it | Operations | Decision |
| --- | --- | --- | --- |
| Another Xcode, which the host selects | The role's `xcodebuild` opens two frameworks inside the selected Xcode at each start. SwiftPM's build service starts its tools with `PATH` and its own variables alone, so three starts of the Swift driver in the consumer check asked `xcrun` with no `DEVELOPER_DIR`. The selected Xcode's `xcodebuild` answered three times, in 2,687 reads of that Xcode. No compiler or linker of that Xcode ran. | 2,754 read by actions, 812 by Collider | Denied to an action. The consumer check stays on the host and requires the host to select the role's Xcode, which the selection step switches. |
| The Command Line Tools' two SDKs | The 1,907 starts of a shim or `xcrun`, each of which read both SDKs' settings. The Mac Studio's, whose caller sets no `DEVELOPER_DIR`, read none. | 39,028 read | Leaves with the shims. |
| Homebrew's `git` | Collider's own `git`: 864 starts outside an action, and 12 that prepare the package repository of the consumer check and of the documentation. It reads `/opt/homebrew/etc/gitconfig`. The Mac Studio's is Xcode's, through the shim. | 10,979 read | Stays the host's with acquisition. The documentation and the consumer check held the same bytes on both hosts. |
| The caller's environment | The three recipes that pass it gave their compilers 117 variables, 39 of them GitHub's and 8 the runner's. CI's build step also holds the job's tokens, which on protected main write the product store and sign its proofs. A framework action received the caller's `TMPDIR` in 1,691 starts. | | Nothing passes from the caller. Collider already [withholds its credentials](collider-architecture.md#execution) from every process it starts: `TestCredentialsLeaveTheEnvironment` holds it to that. |
| `/usr/local` and Homebrew's prefix | `CPATH=/usr/local/include` and `LIBRARY_PATH=/usr/local/lib` reached 62 Swift and 34 Clang starts. No compiler opened a file under either. | | Denied. |
| A paravirtual GPU | `SkiaGraphiteTests`, the consumer check's GPU client and `xcodebuild` open `AppleParavirtDeviceUserClient` and `IOSurfaceRootUserClient`, and the lane asks for `MTLCompilerService`. | 6 opened | The lanes' classes hold: the other sixteen reached the same services on both hosts. |

### macOS confinement

Every macOS build action runs under the
[confinement](collider-architecture.md#macos-confinement): a Seatbelt
profile that Collider writes from the action's declaration, with the
declared Xcode by path and a fixed environment. `collider setup` reports
what it asks of a host. Build the selection from an empty
`COLLIDER_CACHE`, then again warm:

```sh
COLLIDER_CACHE=/absolute/empty/first collider build --results first.json TASK...
```

1. Repeat the build from a checkout at another path, with another empty
   cache and a caller's environment that sets `DEVELOPER_DIR`, `SDKROOT`,
   `TOOLCHAINS`, `CPATH`, `LIBRARY_PATH` and `TMPDIR`. On a host that holds
   two Xcodes, select the other first with `xcode-select` and leave out the
   consumer check, which must then refuse to run. Every key and every
   output digest of the two results must match, and so must another
   host's.
2. Read what the profile refused. Each denial carries the token of its
   action's profile:

   ```sh
   log show --last 1h --predicate 'sender == "Sandbox" AND eventMessage CONTAINS "collider-"'
   ```

3. Name a file that only the host holds in a source. The action must fail
   and print the path the kernel refused.
4. Time a program's start on the host and inside an action, from
   `collider/`:

   ```sh
   collider --go-tool test -run '^$' -bench Start -benchtime 300x -count 3 ./internal/macroot
   ```

The selection is the hosted macOS job's 303 tasks less `sdk.release`,
which reads Linux products that no store holds for an unpublished
revision: 302 tasks in 480 actions. Every action of it runs under the
profile but the consumer check's and the lanes that open a Metal device or
the window server.

On 2026-12-18 the Mac Studio and a hosted `xcode-27` runner each ran the
procedure at the cutover. The Mac Studio runs macOS 27.3 and holds the
role's Xcode at `/Applications/Xcode.app`, which it selects, beside
Homebrew and the Command Line Tools. Its second build ran with a caller's
`DEVELOPER_DIR` and `SDKROOT` naming the Command Line Tools. The runner of
[run 50417750774](https://github.com/nucleus-os/nucleus/actions/runs/50417750774)
runs macOS 27.0.1 on three cores as the user `runner`, and holds the
role's Xcode at `/Applications/Xcode_27.3_Release_Candidate.app` beside
Xcode 27.0, 27.1 and 27.2. It selected 27.1 when the job began. Its second
build ran after selecting another Xcode for the host and moving Homebrew
and the Command Line Tools away, with a caller's `DEVELOPER_DIR` and
`SDKROOT` naming that Xcode.

| Comparison | Result |
| --- | --- |
| Each host's two builds | The same keys and the same output digests: 302 tasks and 647 outputs on the Mac Studio, and the 301 tasks and 646 outputs without the consumer check on the runner. |
| The runner against the Mac Studio, each of its builds | The same 302 keys and the same 647 output digests. |
| The cutover against the prototype's profile on the Mac Studio | Every key changed, because every recipe did. All 647 outputs are the same bytes. |
| The consumer check on the runner while it selects another Xcode | Refused before it builds, naming the selection and the command that selects the role's Xcode. |
| `collider setup` on the runner | Every fact of the role matches. A runner of this image reports System Integrity Protection disabled in [run 50413582783](https://github.com/nucleus-os/nucleus/actions/runs/50413582783) and the authenticated root enabled, which is why the role asks for the second alone. |

| Measure | Mac Studio | Hosted runner |
| --- | --- | --- |
| Cold selection | 2 m 31 s | 23 m 3 s, and 23 m 58 s on the changed host, at a load average above 40 |
| Warm selection, each task cached after a lookup that misses | 7 s | 7 s |

The cutover's first build on protected main changes every macOS key once.
Against the products main held before it, 110 of the 647 outputs change,
for the three causes the prototype found below, and the other 537 are the
same bytes under new keys.
[Run 50424084972](https://github.com/nucleus-os/nucleus/actions/runs/50424084972)
at `5db27415` was that build. Both roles rebuilt everything in 37 m 3 s,
both reproduction jobs passed, the macOS package published and its
consumer passed, the Linux package qualified as the bytes already public,
and the run promoted SDK `0.34.0`. The Mac Studio then planned the 603
macOS tasks of that revision as 600 hits under the run's keys. The other
three are the Apple GPU lanes, which no hosted job runs.

The [prototype](hermetic-macos-builds-plan.md#phase-2--prototype-the-confinement)
ran beside the path it replaced, which `COLLIDER_CONFINED` selected
between, and measured one against the other. On 2026-12-18 the Mac Studio
built both at `90b5e438`. It runs macOS 27.3 with Xcode 27.3 at
`/Applications/Xcode.app`, Homebrew and the Command Line Tools. The cold
builds ran alone, the warm builds twice on an idle machine, and each start
300 times in three trials.

| Measure | The replaced path | Under the profile | [Phase 1's limit](#macos-environment-baseline) |
| --- | --- | --- | --- |
| Cold selection | 2 m 33 s | 2 m 31 s | 2 m 37 s, rebuilt and compared. |
| Warm selection | 10.6 to 11.4 s | 10.2 to 10.3 s | 6.3 to 6.7 s when every task is a hit. Here each task is cached after a lookup that an unpublished key misses. |
| A program's start | 2.1 to 2.4 ms | 9.3 ms | 2.0 ms alone and 8.3 to 8.5 ms behind `sandbox-exec`. |

A recipe's command starts behind `sandbox-exec` once, and everything it
starts inherits the profile at no further cost. At 7 ms a command, the
selection's confined commands add about three seconds of starts.

| Comparison | Result |
| --- | --- |
| The profile from two checkouts: one, and a copy four directories deeper built with a caller's `SDKROOT` naming the Command Line Tools' SDK, an absent `TOOLCHAINS`, Homebrew's `CPATH` and `LIBRARY_PATH`, another `TMPDIR` and another cache | The same 302 keys and the same 647 output digests. |
| The profile against the replaced path on this Mac, which holds Xcode where the prefix map names it | 537 of 647 outputs are the same bytes: the Skia prebuilt and its XCFramework, the documentation, every public check and all but two compiles. The other 110, in 108 tasks, have the three causes below. |
| A bridge source that includes `/opt/homebrew/include/assuan.h` | Clang reports `Operation not permitted`, the action fails and Collider prints `denied: file-read-metadata /opt/homebrew/include (clang)`. |
| The 16 isolated lanes | Each passes inside the profile with no Mach service. `UITests` needs no font service there. |

The outputs that differ from the replaced path's follow from the fixed
environment, and the cutover brought each to every macOS product, once.

| Cause | Outputs |
| --- | --- |
| `SDKROOT` is set. An image the Swift driver links then records the SDK's version, 27.3, in its build version, where the replaced path's recorded the deployment target, 27.0. The image's UUID and signature follow, and its symbol bundle carries the UUID. | The 103 trees the Swift driver links, of 114. The nine libraries Clang links record 27.3 on both paths. |
| A release image names the trees it loads by digest in its run paths. | The release images among those trees, whose dependencies changed. |
| A macro expansion nested in another records its buffer's path. The buffer now lies in the action's own temporary directory, which the checkout's prefix map writes as `./.nucleus/work/TASK/tmp`. | Two objects, of `RuntimeGraphTests` and `GPUMetalTests`. |

The slice, its release assets and the package hold those images, and the
consumer check's record names the package it read.

Two hosted `xcode-27` runners ran the same selection the same day, each
on three cores under macOS 27.0.1 as the user `runner`. They hold the
role's Xcode at `/Applications/Xcode_27.3_Release_Candidate.app`, beside
three other Xcodes, Homebrew and the Command Line Tools.
[Run 50399468544](https://github.com/nucleus-os/nucleus/actions/runs/50399468544)
built under the profile from an empty cache, then warm. It built again
from a checkout four directories deeper and another empty cache, after
selecting another Xcode for the host and moving Homebrew and the Command
Line Tools away, with a caller's `SDKROOT` naming that Xcode's SDK, an
absent `TOOLCHAINS`, `CPATH`, `LIBRARY_PATH` and another `TMPDIR`.

| Comparison | Result |
| --- | --- |
| The runner's two builds | The same 302 keys and the same 647 output digests. |
| The runner against the Mac Studio, each of its builds | The same 302 keys and the same 647 output digests: Xcode at another path, another user, another system version and another checkout path change no byte. |

[Run 50382155603](https://github.com/nucleus-os/nucleus/actions/runs/50382155603)
came first and built the replaced path beside the profile. Its confined
builds failed `sdk.docs` alone: Git ran through a link in the action's
directory and read the configuration of the `/Applications/Xcode.app` its
build names, which the profile hides on a runner. An action's `PATH` now
leads with Xcode's program directories.

| Measure on a hosted runner | The replaced path | Under the profile |
| --- | --- | --- |
| Cold selection | 27 m 41 s on the first runner | 25 m 3 s on the first runner, to its one failure. 14 m 50 s and 15 m 34 s on the second. |
| Warm selection, each task cached after a lookup that misses | 35 s | 25 s on the second runner |
| A program's start, 300 times in three trials | 6.0 to 6.4 ms on the first runner | 23.6 to 26.7 ms there. On the second, 3.5 to 3.8 ms on the host and 15.4 to 16.4 ms in an action. |

The runners differ more than the paths do: the same confined selection
took 25 minutes on one and 15 on the other, and each start was timed at a
load average near 40 after a cold build. Both runners agree with the Mac
Studio that an action's start costs four times a host's, and neither
shows a cold selection that the profile slows.

Programs inside a profile asked for these and were refused. None fails an
action, and none reaches an output: the two checkouts' digests match with
the refusals at different paths.

| Refused | Asked by | Count in one selection |
| --- | --- | --- |
| Listing each directory above the checkout | `dsymutil`, in each of its 120 runs | 120 for each directory |
| `/Library/Preferences/com.apple.dt.Xcode.plist` | `xcodebuild`, which SwiftPM reaches through `xcrun` in the documentation's symbol build | 20 |
| The filesystem control request `(_IO "A" 20)` | `docc` | 43 |
| `/opt`, `/usr/local`, `/private/var/db` and `/Library/Preferences/com.apple.networkd.plist` | SwiftPM, Clang and `codesign` in the same build | 15 |
| `com.apple.FSEvents` | `clang-stat-cache` in the same build | 1 |
| `/Applications/Xcode.app`, on a runner that holds the role's Xcode elsewhere | `dsymutil` and `xcodebuild`, which look for the path the prefix map and their own build name | 42 |

A profile refuses these without a report, because every program asks: the
services that answer for the account, its groups and its per-user
directories, the log, notifications and analytics, the services Foundation
consults about a file's volume, type and quarantine, `/etc/passwd`,
`/etc/group`, the time zone database, the machine's global preferences,
`/dev/tty` and the system information query. Refused its per-user
directories, Foundation keeps temporary files where `TMPDIR` names, and
`docc` stages its archives there.

## Reliability controls

Run the pinned Go suite with the race detector and repeat the failure
fixtures with `-count=3` in `internal/acquire`, `internal/admission`,
`internal/cache`, `internal/execution`, `internal/plan`, `internal/process`
and `internal/product`. The transfer, integrity, service outage, delayed
proof, waiting, admission, interrupted history, work owner exit and
cache lease cases passed three times on Linux and macOS. The Linux
process suite also checked socket isolation on parallel starts.

Add `internal/cijobs` and `internal/cirun` after a change to scheduling:
all nine packages passed three race repetitions on both hosts, with
`TestCheckoutNavigation`. Run the [tree owner test](../../collider/internal/plan/trees_test.go)
the same way. The first reader to close leaves every tree intact even at
a zero budget, and after a child exits with a partial extraction the last
reader removes the orphan and the oldest tree and keeps the recent one.
The [shared extraction test](../../collider/internal/plan/resolve_test.go)
runs eight concurrent consumers. The [Linux child probes](../../collider/internal/process/socketfilter_linux_test.go)
run eight parallel starts, and a separate child holds a thread with its
own filter: the install must report that thread and the launcher must
exit before executing the probe.

The checkout and the account each keep their own budget. Measure them
apart: sum allocated regular file blocks once per device and inode in the
owned digest directories, and compare `collider cache usage` for the
account. Recheck a bound after the last active reader leaves.

### Shared account cache contention

The [process test](../../collider/cmd/collider/cache_test.go) joins the
[cache tests](../../collider/internal/cache/cache_test.go) and
[acquisition fixtures](../../collider/internal/acquire/acquire_test.go).
It starts independent Collider processes with a shared, empty
`COLLIDER_CACHE` and separate working directories. A local fixture serves
the pinned bytes. Explicit signals order the readers, the installer and
the pruner, and every wait is bounded.

1. Hold multiple readers on the same digest. Require one installation
   while it stays leased. Keep a second, idle entry as a reclamation control.
2. Run `collider cache prune --budget 0` repeatedly. Verify the leased
   bytes on each read and reclaim the idle entry.
3. Stall another download after the installer has written partial data.
   Kill only that installer, release a waiting reader and check the
   recovered payload against its digest. No reader may see partial bytes.
4. Release all readers and prune again. Check for leaked staging files
   and unreclaimed entries. Bound retries and report any stuck process.

Run the test in the uncached Collider race suite on both roles. Separately,
build a common selection from two Linux worktrees at the same revision
against one isolated trial cache. Repeat the overlap, owner interruption
and reclamation checks. Keep the normal account cache untouched. Compare
the plan, resolved keys, output digests, run records and allocated blocks
from `collider cache usage` before, during and after the last lease.
Record functional evidence separately from [timing trials](#measuring-a-build).

The checks found three defects, each fixed and held by the process test.
Overlapping prunes met entries another prune had evicted and kept every
lock file, 44,007 of them for 3,536 payloads in one account. A build
reused a result whose payload a prune then took before a consumer staged
it: a resolution now leases what it reuses until it closes. Result indexes
were never reclaimed, 64,593 of them in one account, and are cache entries
now. At `21eac194` two worktrees built one selection across 28 zero-budget
prunes to the baseline's keys and digests, a build killed while admitting
a tree left staging that the next prune removed, and a final prune left no
payload, index, staging or lock file.

### Fresh release fetch

Start a fresh hosted Linux runner and a fresh hosted Mac with the declared
tools, empty product caches and only the checkout and submodules needed
for planning. Use the same candidate revision and expected key map on both.
Follow the [bundle job](../../.github/workflows/ci.yml) and request
`collider build --fetch-only --expect-keys KEYS --output sdk.release:release=FILE sdk.release`
with the map and destination substituted. Compare the downloaded file's
SHA-256 with the verified release output and across roles. Resolving
metadata alone leaves the payload untested.

Require zero executed tasks and record the role, planned and resolved
keys, verified manifest digest, transfer and output digest. The sweep's
`fetch` job does this for every release the plan does not hold, on each
role that hosts one of its targets: `fetches` in `collider ci jobs` names
them, so a platform's package is fetched on its own role while `sdk.release`
is held. Exercise a missing expected product, mismatched key, invalid proof
and damaged download in fixtures. Each must fail without a local rebuild.
Keep these checks distinct from fresh compilation and published consumer
tests.

The [sweep](https://github.com/nucleus-os/nucleus/actions/runs/50220122092)
of `b9c1227c`, with nothing suspended and nothing held, fetched every
release on fresh runners and executed nothing: `sdk.package.linux` on the
Linux role, `sdk.package.macos` on the Mac, and `sdk.release` on both.
Both roles derive one key for `sdk.release` and receive one manifest and
one file.

### Product store inventory

Use the [product store retention rules](collider-architecture.md#product-store).
Each protected attempt records its [inventories](ci-architecture.md#release-qualification)
in the store: the revision, the planned coverage and every hosted task with
its key, verified manifest digest, layers and what it reads, hits included,
with each gap named. The opened inventory protects work in flight, the
closed one adds the attempt's qualifications and unsuccessful jobs, and a
successful sweep adds the swept one. The records outlive Actions logs.

Read one attempt with `collider ci inventory RUN ATTEMPT`. It prints each
stage and how the attempt stands:

| State | Recorded | Meaning |
| --- | --- | --- |
| complete | closed, no gap | Every hosted task had a product, nothing was suspended and no job was unsuccessful. |
| partial | closed, with gaps | A task had no product, the policy left work out, or a job was unsuccessful. The inventory names each. |
| running | opened only, jobs outstanding | The attempt may still publish under the keys its plan lists. |
| interrupted | opened only, every job ended | The attempt was cancelled or lost before it closed. Its plan lists the keys it may have published under. |
| swept | swept only | A sweep rebuilt alike every product it names. |
| unrecorded | nothing | The store has no inventory of the attempt, which is never the same as an empty one. |

`added` is what the closed inventory names that the opened one did not, so
an attempt that reused everything adds nothing. `--since RUN/ATTEMPT`
measures what the newest stage names that another attempt's did not. Each
manifest and layer counts once by digest.

Each state has been read from a protected attempt: `running` while jobs
ran, `partial` with a failing test or a suspension named, `interrupted`
after a cancelling push, `unrecorded` from before the records existed, and
`complete`. [Run 50207416117](https://github.com/nucleus-os/nucleus/actions/runs/50207416117)
at `58b7d558` closed `complete` with a product for each of the 1,652
hosted tasks: 1,652 manifests, 2,297 layers and 5,956,203,914 bytes,
counted once by digest. That is what one revision holds. The
[Linux environment](collider-architecture.md#linux-environment) changed
every key of both roles and added 1,015 layers of 2,887,518,497 bytes,
because a layer whose bytes do not change is stored once under both keys.
The [sweep](https://github.com/nucleus-os/nucleus/actions/runs/50220122092)
of `b9c1227c` recorded the first swept inventory, which is the latest
passing sweep the retention rules root.

Trace a shared hit from two releases, a platform-only publication, a
rollback cohort and the latest passing sweep. Exercise an interrupted
publisher and a missing record. Neither may permit deletion. Protect
historical references until their dependencies have been reconstructed.

Measure registry use with read-only access. Record observation dates,
manifest count, unique stored bytes by digest, new bytes per interval and
bytes reachable only from expired roots. Count shared blobs once. Report
unaccounted bytes and unavailable measurements separately. Separate a
one-time replacement from ongoing growth. Record whether the recoverable
space justifies [collection](product-store-collection-plan.md).

Read together on 2026-12-17, the inventories of the 19 attempts since the
records began 18 hours earlier name 5,506 manifests, 3,944 layers and
14,517,745,027 bytes once by digest. The newest names 5,956,203,914 of
them, and 8,561,541,113 belong to earlier revisions alone. A change that
rekeys a role stores its changed outputs once. The largest were
1,524,774,407 bytes at `f9013694`, 1,803,691,508 at `e01ee509`, which
changed a host package every Linux key then named, and the environment's
2,887,518,497. Three runs changed no key and added nothing.

No root has expired. The package was created on 2026-12-08, so the 90-day
rule releases nothing before 2027-03-08, and no byte is reachable only
from an expired root. Unmeasured: the registry lists 313,205 versions of
the package and reports no size for one, so the products stored before
the records began, and the proofs and records beside each product, are
counted nowhere.

Collection stays deferred. Nothing is eligible. The store is a public
package, and GitHub [charges nothing](https://docs.github.com/en/billing/concepts/product-billing/github-packages)
for a public package's storage or transfer and promises a month's notice
before the container registry's terms change. One day of records
separates no sustained growth from the replacements above. Repeat this
reading once the first roots expire, or on such a notice, and resume the
[collection plan](product-store-collection-plan.md) if the bytes named
only by expired roots are then material.

### Lane comparison

Use the [lane comparison contract](ci-diagnostic-artifacts-contract.md#lane-comparison).
A comparison holds when a failure and a pass of one key appear once, each
with its own result and log, and when nothing but a recorded execution of
the same lane, key, role and trust domain is compared with a failure.

Collider's tests hold each rule on a fixture lane whose tests fail the
first time they run and pass every time after, with nothing its key reads
changed between the two. The fixture runs through the planner, and the
comparison reads the run records the runs leave.

| Rule | Fixture | Result |
| --- | --- | --- |
| A failure and its next execution are one comparison | two attempts of one hosted run, and two runs | one match with the failure, the pass and each one's log; a third run that reuses the pass adds `reused` and no observation |
| Another key is another lane | an edited source; another test filter | no match; `another key` |
| Another trust domain is another lane | the pass read under a pull request's domain | no match; `another trust domain` |
| Another role is another lane | the pass settled on the other role | no match; `another role` |
| A reused result is no execution | the pass in no record read, and a run that takes it from the cache; a hit; a handed-off result | no match; `reused` |
| An interrupted run is no execution | a run cancelled inside the tests; a run killed inside them | no match; `cancelled`; `incomplete` |
| A failure outside the tests is no observation | a program that never started, an input that never arrived, a pass that was not stored | no match; `runner`, `transfer`, `publication` |
| The lane appears once in every form | the text, the JSON and the job summary of one comparison | one heading each, with `assertion: exit status 1` beside the pass |
| Two jobs of one name stay distinct | the same job name in two attempts; two jobs of one name in one attempt | each observation keeps its own job ID; the ambiguous pair gets none and stays two observations |
| Missing evidence is never a pass | an expired artifact, a record never uploaded, an archive holding no record, an altered archive, an oversized one, a record under another job, a record with no log | each listed as unavailable; the failure stays unmatched; the log reads as not retained |
| GitHub places a record, not the record | a fork's branch named `main`; a pull request from the repository; `pull_request_target` | `pull request HEAD:BRANCH` in each |
| A branch is read where a lane can have failed | five runs: passed once, cancelled, a fork's on a branch of the same name, failed then rerun, failed | the two with a failed job read, the passed and the cancelled counted, the fork's left out; a budget of three requests leaves the oldest unread and says so; the race detector holds the runs asked about at once |
| The store selects records and stands for no pass | a producer whose record ran the tests; one whose record reused them; an absent key; a producer elsewhere | a match only for the first; a note for each |
| A branch reading takes the records of failed jobs | a sweep that failed the lane, and the push that passed it in one job while another of its jobs failed | neither passing job's record is taken from the branch; the store leads to the push's, each archive asked for once; a budget spent on the branch leaves the failure unmatched and says which run is unread |

The comparison changes no key and no decision. `collider ci jobs` with the
comparison in the tree resolved the 1,652 hosted keys of `480da913`
unchanged, selected the same nine sweep jobs and held no release, and
`collider report --lanes` exits zero with a match.

Hosted records gave the same result. Reading every attempt of
[run 50036436783](https://github.com/nucleus-os/nucleus/actions/runs/50036436783)
shows `test.UITests.linux-x86_64` under key `9e8a8f70e54b…` failing in
attempt 1 as job 154247775577 and executing to a pass in attempt 2 as job
154271854977, both named `linux-x86_64-tests`, each with its own log
address. Reading the branch over a window that held only the
[sweep](https://github.com/nucleus-os/nucleus/actions/runs/50051889826)
found `test.CompositorWaylandRuntimeTests.linux-x86_64` failing in both
sweep attempts under key `ebeac2d7d9c1…` with no pass among the failed
job's records. The store named attempt 1 of run 50036436783 as that key's
builder, and its record holds the executed pass: 12 records of 4 attempts
in 22 requests.

A failure and a pass under one key say that no input separates them, so
read the failing lane's own log for what did. `test.UITests` failed that
way on both roles, each time in a retained-observation test whose wait
reported a missing update. Three failures were read: both attempts of the
[sweep](https://github.com/nucleus-os/nucleus/actions/runs/50212339491) of
`e8556bd0` and [run 50204475890](https://github.com/nucleus-os/nucleus/actions/runs/50204475890)
on macOS. In each, `reusePoolsStayBoundedAcrossDisjointSnapshots`, a
synchronous test of another suite, held the main actor the process's
tests share for 7.6, 7.9 and 16.4 s, where it takes 4.1 s on a
workstation, and the failing test waited across the hold. An observed
write reaches its update in three main-actor turns. The tests bounded a
wait by five seconds of wall-clock time, and an expired wait gives up in
one turn. The second sweep attempt shows the order: the wait reported two
updates of three, and the next line found the view updated. No update was
lost.

The waits now charge their deadline only for the turns the main actor
takes, so a hold costs one ten-millisecond quantum.
`aWaitOutlastsAHoldOfTheMainActor` holds the actor past the deadline of
each kind of wait. With wall-clock charging it reports the hosted
message, `Expected updates (2, 0), got (1, 0)`, and finds the update on
the next line. The [sweep](https://github.com/nucleus-os/nucleus/actions/runs/50220122092)
of `b9c1227c` held the actor for 7.7 s on Linux and 19.4 s on macOS and
passed the lane on both.

## Open

- **External inputs and other hosts.** The pinned libwayland fixture's
  cursor library carries its installation prefix for icon lookup. The
  framework comparison holds that prebuilt input fixed. Qualify its
  relocation separately. The [Android comparison](#android-chain)
  covers the pinned arm64 package.
- **[Contributor CI](contributor-ci-plan.md#select-collider-and-hygiene-checks-by-input).** Keep full execution until an approved external
  fork exercises the [selection controls](#selection-controls) and
  matched dispatch trials show a saving with planning included.
- **[Reproduction beside the build](#availability-scheduling).**
  [Run 50405614477](https://github.com/nucleus-os/nucleus/actions/runs/50405614477)
  rebuilt every release input with the reproduction jobs starting beside
  the product jobs, and both passed. The Linux reproduction started with
  its role's build job and ended 1 m 46 s before it, and the Mac's started
  24 s after `macos-arm64` and ended 12 s after it: neither waited for a
  second build. Its `await` spans are unread. Read them from the jobs'
  run records before changing the wait's limit.
- **[The processor's gain](#linux-processor).** The hosted benchmark runs
  differed from each other by more than the level changed them, and none
  compared the lanes that draw through Skia. Build the render benchmarks
  at x86-64-v2 and at x86-64-v3 and measure both on one machine while
  nothing else builds. The [processor's rule](collider-architecture.md#linux-processor)
  lowers the level if they show no gain.
- **[Hardware lanes at the processor's level](#linux-processor).**
  `test.gpu-drm` and `test.session-kms` have not run since every Linux
  product moved to x86-64-v3: no hosted runner has their hardware, and
  the workstation's display was in use. Run both on a machine with the
  render node and a free seat, and record the result beside the level's
  other lanes.
- **[Product store inventory](#product-store-inventory).** Every protected
  attempt and successful sweep records its inventory. A partial, a
  running, an interrupted, a complete and a swept attempt are read, and
  complete ones give the storage measure before and after the Linux
  environment. Repeat the reading across attempts once the first roots
  expire on 2027-03-08, and keep [collection](product-store-collection-plan.md)
  deferred until it shows material bytes that only expired roots name.
- **Publication rows no protected run has shown.** Under
  [platform publication](#platform-publication): a shared gate that fails,
  a Mac job that fails while Linux publishes, a tip that advances before a
  publisher starts, a publisher that stops before its tag, and a public
  consumer that fails. Under [unified promotion](#unified-promotion): a
  candidate that fails and a package whose publisher or consumer did not
  finish. Fixtures
  hold each rule except the tip check, which is a step of the publisher
  jobs. Read each row from the first protected run in which it occurs.
- **A version promoted without its public rebuild.**
  [Run 50424084972](https://github.com/nucleus-os/nucleus/actions/runs/50424084972)
  promoted `0.34.0`, the first version since `sdk-consumer` was removed.
  Both candidates passed, `publish-sdk` committed the version 6 m 10 s
  after `sdk-bundle` started and `sdk-publication` ended 2 m 59 s later:
  9 m 9 s in all, against the 11 m 10 s of
  [run 50257754500](https://github.com/nucleus-os/nucleus/actions/runs/50257754500),
  4 m 3 s of them after its promotion. Its jobs' logs are unread: confirm
  from them the first row of [unified promotion](#unified-promotion), the
  macOS candidate running the preceding version's executables beside a
  candidate that differs from it, and `sdk-publication` resolving the
  version before it records. Three failure rows stay
  open after that, and only a run shows them: executables that fail beside
  the candidate, a version that does not resolve, and a job that stops
  between the promotion and the publication.
- **An Xcode update under the confinement.** Deferred until Xcode 27.4 is
  released and the hosted `xcode-27` image holds it on every runner. Then
  follow the [hermetic macOS plan](hermetic-macos-builds-plan.md#phase-4--qualify-clean-hosts-and-xcode-updates):
  move the role to it, read that every task that reads Xcode changes key
  while Linux, Android and portable keys remain, and return to 27.3 to
  the keys and products it had.
- **A file job's charge after its job ends.** The
  [sweep](https://github.com/nucleus-os/nucleus/actions/runs/50051889826)
  of `f9013694` failed `pendingKeymapRequiresOriginalAuthority` in
  `CompositorWaylandRuntimeTests` in both attempts, in the `revoke` case
  alone: the display still reported pending storage when the test's
  three-second pump ended. Every other job of that sweep passed, and it
  recorded no inventory. On the workstation the case passed 40 times,
  and three more confined to one processor. A file job's charges are
  released by an isolated deinitializer, which runs at once when the main
  thread drops the mailbox last and is queued on the main actor when the
  worker does. The test pumps without yielding, so a worker that finishes
  after the revocation would leave the charge counted until the test
  returns. That cause is unconfirmed. Print which side released the
  mailbox last from the next failure before any fix, and check that the
  compositor's loop runs main-actor jobs. The
  [lane comparison](#lane-comparison) places both failures beside an
  executed pass of the same key, `ebeac2d7d9c1…`, in the protected run
  that built it, and shows the lane failing once and passing in the next
  run under another key, `4a178ba0caee…`, on 17 December: the failure
  follows no change to the lane's inputs. Three later sweep attempts
  passed the case under key `3a67c1b7d8fa…`: both of the
  [sweep](https://github.com/nucleus-os/nucleus/actions/runs/50212339491)
  of `e8556bd0` and the [sweep](https://github.com/nucleus-os/nucleus/actions/runs/50220122092)
  of `b9c1227c`. The [run of `752d4c74`](#hosted-job-selection) then
  failed the `unchanged` case under AddressSanitizer with the keymap
  already installed, and passed it alone from the same programs: the
  charge outlived a job that had completed, with no revocation. The
  deinitializer would explain that, the cause stays unconfirmed, and the
  failure is not particular to the `revoke` case.
