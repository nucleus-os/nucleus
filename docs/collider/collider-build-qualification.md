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
snapshot. The repeat case reads the checkout again. Compare overlapping
and disjoint snapshot selections with direct Git reads in
`TestSnapshotMatchesGitSelections`. Trace `TestCatalogKeys` with
`GIT_TRACE2_EVENT` and count two `ls-files` calls and one `diff-files`
per checkout per snapshot, independent of the number of modules.
Its environment case
reads from every key what the task can see of the system: only a Linux
task reads a tree, a task that names a host package layers none, the
tasks that name one are the Wayland benchmarks,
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
| SDK package optimization | First-party SDK Swift compiles of every role and their consumers, the Mac display lane among them | Development, deployed, Android and DocC |
| Mac SDK install path for one unit | Its SDK link and consumers of its tree | Compiles, interface reports and other configurations |
| XCFramework staging implementation | Mac SDK slice, its checks and the release join | Framework builds, Linux slice and DocC |
| Private body, compiler inputs unchanged for clients | The framework's compile and library on every role and configuration, the links of programs above it, their lanes | Every program's objects, every other framework's compile, the public-interface checks |
| Public or package interface, serialized body | Every compile, link and lane that consumes the framework | Frameworks below it and beside it |
| Test source | That suite's objects, link and lanes | Every framework and every other program |
| Native dependency definition | The Linux tasks that ask pkg-config about it | macOS tasks, and Linux tasks that link no such library |
| Lane execution or session prefix installation recipe | Test and sanitizer lanes | Frameworks, program objects and links |
| Sanitizer runtime policy | The address lanes | Every build task and every other lane |
| Recipe source | Every task of the recipe | Tasks of recipes that do not import it |
| Code that derives compile plans or links, in `internal/framework` | Links and lanes, and each compile and public-interface check whose plan it changes | Every compile and public-interface check whose plan it leaves as it was |
| Code that executes compile plans, in `internal/compile` | Every framework compile, public-interface check and their consumers. A role's own package reaches that role's | Other recipes, and the compiles of other roles |
| A Go file that only another system builds | The tasks of that system's role | Tasks of other roles |
| Source deleted from a module | That module's compile and its consumers | Everything else |
| File beside a module's sources, such as a macro's or a preprocessor's input | That module's compile, and what links it | Its clients' compiles, while its interface and module stay the same |
| Import for the linker alone | The importing module's library, and what links it | Every compile, the importing module's included |
| Framework compiler sandbox policy | Framework compilation | Skia prebuilt. A change to the common sandbox implementation reaches both recipes |
| Planner, catalog, command and declaration sources | Nothing | Every key |
| The targets a task is for | Nothing | Every key |
| Checkout layout: the directory a task executes in, or the one a tree is extracted to | Every key | Nothing |
| Toolchain: the declared Xcode, or the Swift tree's digest in the lock | The role that builds with it | The other role |
| One environment tree's digest in the lock | The Linux tasks whose roots hold that tree and what consumes them: a system header reaches every compile, and the test tree reaches the lanes alone | Tasks whose roots hold other trees alone, and every macOS key. Node, the JDK, the NDK and the Android SDK reach no framework, test or sanitizer task |
| A Mac's own files: a Homebrew package, a file under `/usr/local`, `/Library` or the home, the Command Line Tools, the Metal Toolchain | Nothing | Every key and every macOS output |
| A second Xcode installed on a Mac, or selected for it, while the declared one is present | Nothing | Every key and every macOS output |
| A variable in the caller's environment on a Mac, `DEVELOPER_DIR` and `SDKROOT` included | Nothing | Every key and every macOS output |
| The directory a Mac keeps the declared Xcode in | Nothing | Every key and every macOS output |
| A Mac's system volume unsealed | Every macOS task that host executes, under keys of its own. Publication and reproduction refuse it | The keys other hosts derive |
| The profile's text in `internal/process`, or the fixed environment in `internal/macroot` | Every task of the recipes that import the package | Tasks of recipes that do not |
| A host package's declared version | The lanes that run on the host and name it | Every task that runs in a root |
| An environment's layers or mounts in `internal/linuxroot` | Every recipe that builds a root, and the compiles and interface checks whose plan states the changed root | Recipes that import no root, and compiles and checks when the edit leaves their root as it was |
| Configuration flags | That configuration's tasks | Other configurations |
| Import on Linux alone | The importing module's Linux tasks and what consumes them | Every macOS key, the Android host, unrelated Linux frameworks |
| Import on every platform | The importing module on each role, and the package Android builds | Frameworks that do not consume it |
| Policy alone: a module stops being public | The public-interface check of each public framework that can import it, over the interface it already has | Those frameworks' compiles and every program's objects |
| Ownership alone: a module's domain or shipping targets | Nothing | Every key |
| File in the submodule directory a module includes from | That module's compiles, the SDK sources that stage it and what consumes them | Modules that do not consume it. An edit elsewhere in the submodule reaches nothing |
| Module move | The module's own tasks and their consumers | Everything else |

### Independence fixtures

Use the manual [Windows Swift relocation workflow](../../.github/workflows/windows-swift-relocation.yml)
on a fresh standard Windows runner without Swift. The
[extractor](../../tools/extract-windows-swift.py) verifies the pinned
bundle, reads MSI tables without invoking installer actions and restores
the three declared trees under a different local application directory.
Review the cabinet offsets, member IDs and runtime directory properties
when the release changes. Keep the original SDK, compiler and runtime
digest as the gate before running any extracted program.

Run the AppContainer Swift and C++ fixture from two build directories.
Require equal objects and executables, then reproduce the native Windows
frameworks, public interface loads and tests against stored products.
Keep all extracted files on the runner. This probe publishes nothing
and leaves normal Windows setup unchanged.

Select `compare` to run the installer and extractor on separate clean
runners at the standard Swift root. Compare the two verification and
installation steps after download. Both jobs then check the role digests
and run the AppContainer fixture, skipping product reproduction.
In the [Swift 6.4.4 comparison](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50734289924)
both passed. Verifying the bundle and installing took 65 seconds versus
77 seconds for verification and extraction. This single pair measures
isolated setup costs. Routine CI overlaps installation with the host
survey. Keep the installer unless a revised extraction path demonstrates
a saving with that overlap.

The [Swift 6.4.4 relocation run](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50730744398)
on `windows-2025-vs2026` matched the declared digest under
`C:\Relocated Swift\Programs\Swift` and reproduced all 28 selected
products, including nine public interface checks, the toolchain fixture
and Windows input tests. Files must inherit the destination directory's
permissions for the AppContainer read grant to reach them. A same-volume
move from private scratch space retained a restrictive ACL and Windows
refused to start Clang. Use a relative debug compilation directory so
Swift applies its prefix map before splitting off a common drive root.
This run establishes reproducibility. Compare setup costs on equivalent
fresh runners before changing how routine jobs obtain Swift.

The read grant on the checkout must also be complete before anything is
extracted there. Windows passes it on to one file after another, and a
directory made while it does can stay closed to every container. In
[run 52059779474](https://github.com/bitmeadowhq/bitmeadow/actions/runs/52059779474)
the first action brought the grant 7 s into the 14 s extraction of Skia's
tree. Clang then reported Dawn's and the Vulkan allocator's headers as
missing, though the tree held them. The runs before had built Skia
themselves, long after the grant. The planner now has a container read the
checkout before the first task starts.
`TestConcurrentTasksShareOneExtractedTree` holds that order on every host,
and `TestAContainedHostOpensTheCheckout` the grant on Windows.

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
| [Threaded browser fixtures](../platforms/web/web-platform-qualification.md#threaded-runtime-controls) | All affected probes for harness changes, individual probes for fixture edits | Compilers, runtime and Web distribution for fixture-only changes | 3 |
| [Worker graphics](../platforms/web/web-platform-qualification.md#worker-graphics) | Worker control and application for surface changes, both browser paths for shared device changes | Threaded Skia for fixture edits, CPU-only pthread probes, native builds | 3 |
| [Worker application](../platforms/web/web-platform-qualification.md#worker-application) | Application check for script edits, linked client for Swift fixture edits, threaded runtime and distribution for the Observation patch | Linked client for script edits, threaded frameworks for fixture edits | 3 |
| [Independent progress](../platforms/web/web-platform-qualification.md#independent-progress) | Application, progress and measurement for worker loop edits, only progress and measurement for motion probe scripts | All three share the linked client. Only the measurement needs a physical display and runs alone | 3 |
| [Web SDK](../platforms/web/web-platform-qualification.md#threaded-sdk-delivery) | Pthread ABI changes reach every linked browser object, the sole Web archive, worker assets and application checks | Independent portable compiler fixtures, native SDK and native hosts | 6 |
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
differed in build identifier and dynamic strings alone. An edit to a
recipe in the same change, such as `internal/compile` for every compile,
gives its tasks new keys and hides this accounting. Compare output slots
then: the 18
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

Compare `collider plan` and the run record for `sdk.release-check` on
each role. On macOS follow the `sdk` compiles
through the public interface report, framework links and `sdk.slice.macos`.
Editing only the SDK README should reuse all framework products and both
surface reports.
For Linux runtime prefixes compare the installed interfaces with the
public modules reachable from that prefix. Reject package and private
interfaces. Check each staged slice before publication. Reject a published
requirement or a tracked SDK lockfile in this repository's own packages.

A version is read back once it is public. From
`collider/`, set `BITMEADOW_SDK_VERSION` to a public version and
`BITMEADOW_SDK_COMMIT` to the commit `collider ci versions` lists for it, and run
`collider --go-tool test -v -count=1 -timeout 15m -run '^TestPublishedSDK$' ./internal/fixture`.
This post-publication check generates a disposable manifest independently
of the candidate fixtures. Require a clean public resolution, a lockfile that holds the version at
that commit, and isolated build, cache, security and configuration
directories. The resolution downloads the binaries the manifest names for
the host and builds nothing. The [samples workflow](https://github.com/bitmeadowhq/samples/actions/workflows/samples.yml)
owns application builds and tests separately. Read its result for the
tag among the SDK repository's
[Samples runs](https://github.com/bitmeadowhq/bitmeadow-sdk/actions/workflows/samples.yml),
each named for its version.

For [SDK documentation](../distribution/swift-sdk-distribution.md#sdk-documentation),
follow the Pages root to the newest site. Check the declaration tokens
in `data/documentation/bitmeadowui/rect.json`, resolve the referenced
geometry type and load the preceding version's landing page and module data.

#### Platform packages

Each platform has a package, which
[a delivery joins](ci-architecture.md#release-qualification) as `sdk.release`.
`sdk.package.linux`, `sdk.package.macos` and `sdk.package.windows` are each
one SwiftPM target's complete package. Export
one with `collider build --output sdk.package.linux:release=FILE sdk.package.linux`.
Its manifest names one platform and fails on any other with the platform it
supports. It carries the products, usage instructions, SDK skill, notices
and that target's measured API and ABI and its assets. Beside the package
are the symbols its documentation is rendered from, and no site.
`sdk.package.android` and `sdk.package.web` hold one download, its
descriptor and the record, and no manifest.

Read `releases` in `collider ci jobs` for the release's gates, checks and
inputs. Compare the keys of these edits
with the unedited tree. A task below a changed one has no key until that
task is built, so build the Linux package to see what the edit reaches.

| Edit | Changes | Must keep its key |
| --- | --- | --- |
| A public member of a shared framework | Both slices, both surfaces, both release checks and consumers, the documentation | Both Skia prebuilts |
| A Linux implementation outside the public frameworks | `sdk.slice.linux`, its release check and consumer, `sdk.package.linux`, the documentation, which reads that package | Every macOS task and, once built, `sdk.surface.linux-x86_64` and `sdk.symbols.linux-x86_64` |
| A role's baseline in `sdk/abi` | That role's release check | Both slices, both surfaces, the other role's release check and package |
| The Android Gradle template | `android.distribution`, `sdk.package.android`, `sdk.release`, the isolated Android consumer | Every other platform's package |
| The package README | Both slices, both release checks and consumers, both packages, the documentation | Every framework product and both surfaces |

A changed digest, a missing proof, a failed required check, a job without a
machine and a pull request each leave the release unqualified. The
tests in `collider/internal/product` and
`collider/internal/cijobs` hold those rejections. Read the hosted verdicts
from the `verdict` artifact.

#### Version publication

A delivery joins the qualified packages and their documentation as
`sdk.release`, and one version exposes it under the
[publication contract](../distribution/swift-sdk-distribution.md#publication-contract).
Exercise a change to the assembly, the delivery records, the publisher or
the [delivery jobs](ci-architecture.md#delivery) on protected main, and read
each row from the run and from `collider ci versions`:

| Event | Required result |
| --- | --- |
| A push changes the SDK | The run qualifies each platform's package and starts no delivery. No version appears. |
| A delivery is started and the newest qualified packages are new | `assemble` builds nothing of a platform and SwiftPM resolves the joined package while nothing is public. Every job runs on Linux. `publish-sdk` pushes exactly one version. `sdk-publication` resolves the version at the publisher's commit, then records the promotion with each package. `tag` puts `sdk-VERSION` on the revision. |
| No Mac was available to the newest revision, and a delivery is started plainly | It takes the newest revision that qualified every platform, and its summary names the newer one with macOS untested. |
| The same, started with `without=macos` and a reason | The version carries the other platforms. The promotion, the release record and the notes name macOS and the reason, and the notes the last version that had it. `swift package resolve` on a Mac fails naming that version. |
| macOS qualifies at that revision afterwards and a delivery is started | A new version from the same revision adds macOS. Its notes say so, and list what macOS breaks since the last version that had it. |
| `without` names a platform that failed, qualified or has no record, or Linux | `select` fails naming it and no version appears. |
| The release removes or changes public API of the newest version | `collider ci changes` lists each break in `assemble`. The version is `0.0.P+1` before 0.1 and `0.N+1.0` from then on, and its commit, tag and GitHub release list the same breaks. |
| A version is published | Exactly one GitHub release appears, under its tag. It carries every platform's binaries, which the manifest downloads from it, and lists the commits since the version before. |
| The release only adds API or changes implementation | The comparison lists nothing and the version is `0.N.P+1`. |
| The comparison was made with another version than the newest | `publish-sdk` fails naming both and publishes nothing. |
| A later revision qualifies the same packages | `select` finds them published. Every later job is skipped and no version appears. |
| A platform's check fails | Its package does not qualify at that revision, and the others do. A delivery takes the newest revision where every platform did. |
| A shared check or gate fails | Nothing qualifies at that revision. |
| `main` advances during a delivery | The push cancels its predecessor's verification and not the delivery, which finishes its own revision. |
| A delivery's run is started again | The publisher refuses, names the command that retries, and publishes nothing. |
| A platform's application does not build, run or draw on the push | Its package does not qualify, and a version cannot leave it out: the platform failed. |
| Some platforms qualify on a push and another waits for a machine | `join` joins and resolves those that did, and succeeds. |
| A push changes nothing its packages or their join are made from | `join` is skipped, and the run still names its packages for the Bitmeadow CLI. |
| Two platforms' packages cannot be joined, or SwiftPM does not resolve the result | `join` fails on the push. In a delivery `assemble` fails, `publish-sdk` is skipped and no version appears. |
| The publisher stops before its push | Neither a commit nor a tag is public. The next delivery replaces the draft release it left. |
| A delivery follows one that stopped after the version's tag was pushed | The publisher names the same version, publishes its draft, and the missing records are completed under it. |
| An asset answers 404 just after the release is published | The publisher asks for it again for up to a minute. Any other answer fails at once. |
| The public version does not resolve at the publisher's commit | `sdk-publication` fails before it records. The release stays incomplete, and the next delivery reads the version back again. |

Assemble a qualified revision's release at its checkout with
`collider ci assemble FILE`, or a local build's with
`collider build --output sdk.release:release=FILE sdk.release`.
In `collider ci jobs` verify that no job builds `sdk.release` and that
each package requires its own target's
[checks](ci-architecture.md#package-qualification) and no other's.

`collider ci assemble` also runs `sdk.resolution`, which a local build runs
by that name: an empty package resolves the joined one through a SwiftPM
mirror of the public URL and takes the archive's binaries from SwiftPM's
download cache, in a root without a network. It reads each descriptor from
the commit SwiftPM resolved, installs the Android ZIP with the CLI verifier
and checks the Web archive. It fails on a described platform it has no check
for, and builds nothing.

Two pushes with the same packages show the join's reuse. The first runs
`join`, whose log publishes `sdk.docs`, `sdk.release` and `sdk.resolution`.
The second skips it, its `verdict` prints `"stored": true`, and both keep an
`sdk-candidate` artifact that names the same `assembly`. A change to a
package, to the documentation or to the code that joins and resolves runs
`join` again. Repeat a push's join locally with its `verdict` artifact at its
revision: set the run's `GITHUB_` variables and run
`collider ci assemble FILE --rehearse VERDICT --index INDEX`, whose index must
differ from the run's only in `expires`.

Follow a version from `collider ci versions` to its promotion, then
`collider ci qualified RELEASE REVISION` for the inputs of each package the
promotion lists. A version without a promotion was published before the
records existed. A promotion through 0.0.2 lists no packages. The store also
holds the publications of releases delivered through 0.0.2 and the
consumptions of platform packages through 0.40.0. Nothing reads those
records now.

`TestAVersionIsExactlyThePackagesEachPlatformAssembles` in
`collider/internal/release` assembles a release from two packages and
requires the manifest sections, trees and assets to be theirs. It refuses a
shared file the packages disagree on, a platform declared twice, a download
from another release, an entry the record does not list, a
manifest for several platforms and a release without documentation.
`TestADeliveryCompletesTheNewestQualifiedRevision` in
`collider/internal/cijobs` holds what a delivery selects: the newest
revision that qualified every platform and no older one, and a version only
when the newest does not expose its packages.
`TestAVersionLeavesOutOnlyWhatWasNotTested` beside it holds which platform a
version may leave out. `TestPublication` in
`collider/internal/release` drives the publisher against a
local repository: an archive that is not its digest, a push the remote
refuses in part, a retry, a damaged
asset, a manifest that downloads from elsewhere, a release without
documentation and a publication interrupted after
its tag, which the next one completes under the same version.
`TestAVersionHasOneRelease` holds what the version's GitHub release
carries, that an interrupted draft is replaced and that a public release is
left alone. `TestPublishedAssetIsAwaited`
serves an asset on the third request and requires its digest, and requires
a server error to fail on the first. The tests in
`collider/internal/product` hold that a promotion is read only for its own
version and only under protected main's proof.

In [run 50226981673](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50226981673)
a release's asset answered 404 one second after the release was created,
which is why the publisher waits for a missing asset.

[Run 50537942280](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50537942280)
published [0.0.1](https://github.com/bitmeadowhq/bitmeadow-sdk/releases/tag/0.0.1),
the first version with one release, from `bd07ed6e`. Verification of that
push had started no delivery. Both candidates passed while the repository
had no release, the one that appeared carries all 42 binaries, and the
public read back resolved the version from it. The store holds its promotion,
and `sdk-0.0.1` marks the revision. Its
[samples](https://github.com/bitmeadowhq/bitmeadow-sdk/actions/runs/50538346751)
passed. The delivery took 6 m 46 s.

The runs below published each platform's package ahead of the version.

[Run 50036436783](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50036436783)
promoted `0.29.0`, the first version from published packages.
[Run 50052374976](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50052374976)
held that version while hosted macOS was switched off and the Linux package
advanced, and [run 50056053102](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50056053102)
switched it on and promoted `0.30.0`, which joins the package the
earlier run published with the macOS package already public. Its second
attempt repeated every job, found the release public and added nothing. The two
versions' qualifications name 177 inputs each, 172 of them the same key
and product.
[Run 50331752118](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50331752118)
carried the chain that ends at `sdk-publication`. It rebuilt nothing and
read `0.33.0` published with nothing missing. A version promoted through
that chain stays [open](#open).

#### First binary release

The [retired](../distribution/swift-sdk-distribution.md#publication-contract)
SDK 0.8.0 came from `d37442af` in [protected verification](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49620988921).
Its sample jobs were cancelled. Independent clean resolutions of the
[pinned samples](https://github.com/bitmeadowhq/samples/tree/7f1eba9997297cb0916a0a8248d907324889888a)
passed on Linux and Xcode 27.3. The macOS manifest
declared 39 binary targets and zero Swift source targets.
Four applications built on both hosts.
The persistence test passed.
The GPU example built and passed 36 tests on macOS. The GPU and Foundation
clients ran on both hosts. Linux also ran the desktop and session
client. Both saved macOS clients passed the same-tag replacement control.
The [Pages root](https://bitmeadowhq.github.io/bitmeadow-sdk/) selected
0.8.0, its `BitmeadowUI.Rect` page linked to `BitmeadowGeometry.Rect`, and the
0.7.0 site remained available.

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
2. Cold: copy the seed to a fresh cache, remove the worktree's `.bitmeadow`,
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

### Cross-module optimization across native frameworks

Use the current release configuration as the resilient control.
Evaluate applications built with their frameworks in separate runs.
Key every client that can see implementation details on the binary modules
it loads. An unchanged textual interface cannot establish reuse in that case.

The December 2026 investigation used the same sources at `b5874929` and
disposable local Collider configurations. Each first-party Swift library
used `-wmo -O`. Keep test access enabled except in the two Mac distribution
probes. Preserve package names, module boundaries, dynamic linking, program
flags, C settings and third-party package settings. The table defines the
library inputs for repeating the experiment.

| Build | Evolution and textual interfaces | Additional Swift flags |
| --- | --- | --- |
| Release | Yes | None |
| Package | Yes | `-allow-non-resilient-access -package-cmo` |
| Disabled | No | `-disable-cmo` |
| Default | No | None |
| Cross | No | `-cross-module-optimization` |
| All | No | `-cross-module-optimization -Xfrontend -enable-cmo-everything` |

Use loaded module keys for all except Release. The Mac probes repeat
Package and All with testing disabled, using the SDK compiler
settings in the first case and the same development link layout in both.
These programs measure compiler policy. They cannot establish SDK binary
compatibility or the cost of installing an XCFramework.

On Linux, Swift 6.4.3 and 6.4.4 both aborted in the LLVM verifier compiling
`CompositorInput` under Default and Disabled. The compiler reported
invalid linkage for the private `LinuxOwnedFileDescriptor.Descriptor` in
`LinuxPrimitives`. Default named its metadata and `HandleKind` witness
table. Disabled named its nominal type descriptor. Release and Cross
compiled on both toolchains. Compare the 6.4.3 runs
`20261217T044625.483Z-761592768` and `20261217T044940.374Z-1780703194`
with `20261217T045342.320Z-2151653866` on 6.4.4. The latter selected
all four configurations in a separate cache. Repeat these compiles
after a toolchain change. A passing Cross compile alone does not
demonstrate a compiler fix.

Without library evolution the import of the C++-enabled `WaylandServer`
also required C++ interoperability in `WaylandTestSupport`. Match that
test helper's C++ mode across the Wayland comparisons. Keep the same
Swift declarations and wire checks.

#### Build cost and emitted code

Use a separate `COLLIDER_CACHE` on each host. Build the same roots in
each configuration before timing programs. Compare the plan with the
resolved compile arguments, consumed slots and run records. Sum file
sizes in the linked trees and binary module archives separately. Exclude
separate debug symbols. The programs include `LayoutBenchmarks`,
`LayoutWorkloads` and the library `BitmeadowApp`. The historical matrix
also included the retired standalone solver benchmark.
Linux also includes `HeadlessBenchmarks` and `LinuxBenchmarks`. Exclude
Wayland from this comparison so that all six columns have the same
products. The two machines have different selections.

| Measurement | Release | Package | Disabled | Default | Cross | All |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Linux, 38 linked trees (MB) | 24.19 | 24.19 | 23.40 | 23.33 | 24.06 | 24.06 |
| Linux, 27 Swift modules (MB) | 19.62 | 19.62 | 7.47 | 8.69 | 10.47 | 10.47 |
| Linux, sum of 38 compile task execution times (s) | 97.4 | 96.7 | 85.8 | 85.2 | 83.5 | 83.7 |
| Mac, 23 linked trees (MB) | 8.36 | 8.36 | 7.45 | 7.39 | 7.64 | 7.64 |
| Mac, 18 Swift modules (MB) | 13.84 | 13.84 | 4.84 | 5.58 | 7.06 | 7.06 |
| Mac, compiler CPU time (s) | 49.4 | 47.6 | 43.4 | 40.7 | 41.7 | 42.0 |
| Mac, elapsed time (s) | 38.8 | 38.5 | 36.4 | 34.4 | 35.1 | 35.4 |

Each configuration compiled its products once. Release went first and
later builds could reuse the Clang module cache. Linux compile tasks
overlapped and ran beside other tasks in their own graph. These observations
do not qualify cold build speed. On the Mac, Package and All with testing
disabled respectively took 39.3 and 36.7 seconds and linked 8.15 and
7.46 MB. The Studio ran Xcode 27.3 build `27C5035i` with Apple Swift 6.4.4.

Inspect the demangled symbols of the linked Linux BitmeadowUI library.
Release, Package and Disabled imported generic solver entry points.
Default specialized measurement but imported generic layout. Cross
and All emitted concrete layout, sizing and measurement for the view
host. On the Mac all 18 binary module digests matched between Cross
and All. A difference in linked file size alone cannot prove specialization.

#### Runtime comparison

Rotate the [19 retained view workloads](../frameworks/ui/native-layout-qualification.md#live-view-workloads)
through each configuration in complementary launch order over 20 trials.
Check each edit against a freshly built tree and compare all 19 change
records between configurations before timing. Use the native series,
including mutations and delivery. For each of the 59 operations with
more than 20 samples, divide its percentile by the same percentile in
Release. The table shows the unweighted geometric mean of these ratios.
This describes the workload set. It gives no weight to actual operation
frequency in an application.

| Host and percentile | Release | Package | Disabled | Default | Cross | All |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Linux p50 | 1 | 1.000 | 0.801 | 0.782 | 0.750 | 0.748 |
| Linux p99 | 1 | 1.019 | 0.792 | 0.770 | 0.741 | 0.742 |
| Mac p50 | 1 | 1.001 | 0.798 | 0.778 | 0.730 | 0.728 |
| Mac p99 | 1 | 1.005 | 0.791 | 0.762 | 0.713 | 0.711 |

Linux used CPU 6 in run `20261217T045359.642Z-661355577`. The Mac
run `20261217T044933.855Z-2268125987` also repeated Package and All
without testing. Their p50 ratios were 0.884 and 0.620, and p99 ratios
were 0.880 and 0.619. With test access held constant, the mixed inbox
edit fell from 255 to 168 µs on Linux and 303 to 193 µs on the Mac
between Release and Cross. Narrowing a wrapping view went from 93 to
97 µs on Linux and 113 to 107 µs on the Mac. Keep this comparison
separate from the [cross-engine fixtures](../frameworks/ui/native-layout-qualification.md#workloads-and-timing).

Run the [native headless workloads](../architecture/system-architecture-qualification.md#native-release-comparison)
in a fresh process per build in forward and reverse order. Each launch
has three samples. Linux used CPU 6 for the headless program. The 21
workloads agreed across builds on input sizes, seeds, sample counts,
semantic checksums, structural counters and budgets. The table shows
the mean of the two process medians in milliseconds. Use it to locate
large costs. Small differences need independent confirmation.

| Linux workload | Release | Package | Disabled | Default | Cross | All |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 10,000 flat views | 100.66 | 96.56 | 85.99 | 89.52 | 85.54 | 88.22 |
| Localized edit at depth 4,096 | 1,554 | 1,549 | 1,544 | 1,547 | 1,551 | 1,570 |
| 2,000 paragraphs, local edits | 8.25 | 8.24 | 7.29 | 7.24 | 7.36 | 7.93 |
| Virtualized list and grid, 10,000 items | 1,740 | 1,815 | 1,731 | 1,737 | 1,751 | 1,768 |
| Register 48 × 48 image | 1.091 | 1.096 | 0.419 | 0.414 | 0.400 | 0.393 |
| Apply and snapshot 10,000 layers | 8.65 | 8.59 | 4.29 | 4.41 | 4.35 | 4.50 |
| Validate sparse transaction | 6.55 | 6.70 | 3.40 | 3.36 | 3.36 | 3.34 |
| Complete 1,000 animations | 1.030 | 1.029 | 0.579 | 0.557 | 0.554 | 0.555 |

The large transaction and animation gains persisted with cross-module
optimization disabled. They do not require the extra serialization flag.
Neither a deep edit nor virtualized scrolling showed comparable gains.
Investigate the work done per update separately.

The four Linux host workloads ran on CPUs 6, 8, 10 and 12. All four
matched on the same semantic checks. Projecting the 10,000-node
accessibility tree took 40.37 / 41.48 / 34.91 / 34.22 / 34.27 / 33.65 ms
in table order. The reactor results varied by operation. Exclude the
All launch that overlapped a session test. Use the replacement run
`20261217T050437.490Z-3253822850`. Normal desktop activity continued
throughout. A toolchain installation ran on CPU 14 during part of the
headless and host sampling.

Run the [Wayland protocol measurements](../graphics/render-benchmarking.md#wayland-protocol-measurements)
with the same C++ mode for the helper in all four buildable configurations.
Keep one uncontended three-iteration process per configuration on CPU 2.
Discard runs that overlapped builds or tests in another checkout. The
table shows geometric means of per-case ratios to Release. Each case
uses the median trial throughput or median trial round-trip p99.

| Build | Measurement key | Seven protocol rates | Protocol p99 | Eight full-image rates | Full-image p99 |
| --- | --- | ---: | ---: | ---: | ---: |
| Release | `7e3d48d0755d` | 1 | 1 | 1 | 1 |
| Package | `f37ec34a735d` | 1.001 | 0.975 | 0.995 | 1.015 |
| Cross | `8ab49c64583f` | 1.182 | 0.822 | 0.990 | 1.003 |
| All | `f4889aa19473` | 1.178 | 0.870 | 1.009 | 0.992 |

Input rose from 112,477 to 146,814 batches per second in Cross.
The 4K SHM import rose from 717 to 721 batches per second while
round-trip p99 rose from 1.71 to 1.84 ms. Recheck tails with matched
trials before changing compositor policy. These are CPU and protocol
measurements. They do not establish GPU frame time or display latency.

#### Incremental build check

For each Linux configuration, build `LayoutBenchmarks` and a lane with
`AppTests` and `UITests`. Warm all six selections. The original runs
used separate solver suites before integration.
In `LayoutSolver.layout`, change only the solve branch from `break` to
`changed.reserveCapacity(4)`. Replan and rebuild. Restore that one line
and repeat. Check the actual object digest for BitmeadowUI as well as its
compile key. Count the program objects tasks among compiles.

| Configuration | Compiles executed | All tasks executed / 51 | BitmeadowUI object changed |
| --- | ---: | ---: | --- |
| Release | 5 | 16 | No |
| Package | 10 | 21 | No |
| Disabled, Default | 1 | 12 | No |
| Cross, All | 10 | 21 | Yes |

The original plan resolved 306 hits. The edit identified six immediate
misses and 120 tasks waiting for outputs. Release retained the textual
interface and changed the binary module. Package paid for recompiling
BitmeadowUI without changing the object. Disabled and Default retained the
same binary module for this particular edit. Cross and All embedded the
changed implementation. All six lanes passed. Restoring the source hit
all 306 original keys with identical outputs. The original, changed and
restored runs were `20261217T050018.425Z-2998389124`,
`20261217T050028.735Z-3370389727` and `20261217T050116.917Z-1244228302`.

#### Decision

Prioritize Cross for applications built and installed with their
frameworks. The [native Swift deployment plan](native-swift-deployment-plan.md)
sequences compiler qualification, desktop isolation and
the change to development cache keys. Keep the existing checks until
their replacements pass. The extra frontend flag in All showed no
consistent advantage. Keep Package out of ordinary development builds.
It increased recompilation in the body edit without a comparable runtime gain.

### Static programs and the Swift runtime

The Package and All columns of the [preceding study](#cross-module-optimization-across-native-frameworks)
measured other builds than they name. Swift 6.4.4's driver drops
`-allow-non-resilient-access`, `-package-cmo` and the `-ir-profile`
flags without a diagnostic unless each follows `-Xfrontend`. It honors
`-enable-cmo-everything` only when given directly: behind `-Xfrontend`,
or beside `-cross-module-optimization`, the other mode wins. Package
therefore repeated Release, and All repeated Cross. Check a compiler
policy by its effect on a client's undefined symbols, never by a
passing build. `TestPackageOptimizationInlinesAcrossModules` does so for
the `sdk` configuration's flags on either host. SDK builds before
2026-12-19 carried neither flag, so they measured no package optimization.

`benchmark.layout-policy.linux-x86_64` runs one layout driver under each
[policy](../../collider/internal/layoutbench/policy.go) beside the
reference engines, in rotating order over 20 trials. The table gives the
geometric mean, over the 60 operations that do work, of each median of
trial medians divided by Release's. Runs used CPU 6 of an i9-13900KF on
2026-12-18 with Swift 6.4.4. Separate rounds share the Release control.

| Policy | Ratio |
| --- | ---: |
| Package, flags passed to the frontend, test access on / off | 0.894 / 0.771 |
| Cross, test access on | 0.885 |
| `-enable-cmo-everything` without evolution, test access on | 0.882 |
| Release without test access | 0.863, 0.865 |
| Cross without test access | 0.761, 0.761 |
| Cross, one static image | 0.775, 0.776 |
| Cross, static image and static Swift runtime | 0.649, 0.648 |
| The same with thin LTO | 0.624, 0.620 |
| The same with full LTO | 0.615, 0.613 |
| The same with a profile, without LTO | 0.620, 0.615 |

The profile came from the live view workloads, which share no trace with
the ranked ones. It slowed the first edit of the large tree by about a
third. `-enable-cmo-everything` without test access does not compile:
the compiler rejects `View.acceptTranslation` in a client for the linkage
of a function it calls. LLD, which LTO needs, cannot mark an image as
needing x86-64-v3, so those programs are fit only for measurement.

The static runtime replaces each `swift_retain` call through the
procedure linkage table with a direct call and adds about 21 MB of code
to the program. A process must then hold all its Swift in that image.
The table precedes the replacement of the solver core. One run after it
gave 0.912 without test access, 0.783 for Cross, 0.666 with the static
runtime, 0.628 with full LTO and 0.601 with the profile. The processor's
other load was not recorded for that run.

The same policy builds the compositor and the shell, each about 160 MB on
disk with its own Skia and Swift runtime.
It is the `deployed` configuration of the default runtime, which
`collider test session-kms.linux-x86_64` runs the session suite over and
`session-seat.linux-x86_64` runs on the machine's own display.

Test suites build in `release`. `collider test deployed-SUITE.linux-x86_64`
repeats a suite as one such image, with test access: use it when a
change to these flags, the compiler or a library's boundary could
change what optimizing across modules does. It runs only by exact name
and no hosted job runs it. The toolchain ships Swift Testing as a shared
library alone, so `swift-testing.static.linux-x86_64` builds its archives
from the release of the same compiler, unpatched, and fails when the
versions differ. Move the revision in `internal/swifttesting` with the
toolchain. On 2026-12-19 every unit suite and GPU lane of the Linux role
passed this way, 70 in all.

Compared before it became the default, on 2026-12-18 and 19:

| Measurement | Static against Release |
| --- | --- |
| Session suite on virtual displays | 67 tests passed |
| 30 headless workloads, geometric mean time | 0.740 (0.962 from test access alone) |
| Seven Wayland protocol workloads, rate / p99 latency | 1.30 / 0.72, test access on in both |
| Compositor CPU per frame, median, kitty tiling at 120 Hz | 0.75 to 0.88 |
| Compositor and shell proportional memory | 141 against 143 MB, 146 against 144 MB |

The frame times come from eight alternating rounds of each runtime on an
RTX 4090 while a browser played video. A Release round skipped 45 refreshes
while compilers ran. One earlier static round skipped three refreshes in a
motion with no recorded cause; the nine static rounds after it skipped
none. Record the processor's other load when repeating this.

### Mac frames under each policy

**December 30, 2026 UTC. The SDK compiles by role, and the Mac display lane
builds as it does.** The lane built `release` until then: resilient library
boundaries, test access and no package optimization. Local configurations
built its fixture under other policies from the sources at `b8a00cdfe`. Each
ran `scrollAfterIdle` and `mutationToPresentation` on the M2 Ultra's
display, once except for Role. Compare instructions, since
[clocks vary](../frameworks/ui/native-layout-qualification.md#mac-core-placement).

| Policy | Run |
| --- | --- |
| Release | `20261230T000628.116Z-3269870007` |
| Release, `-enforce-exclusivity=unchecked` | `20261230T001610.223Z-4157310997` |
| SDK until this change: package optimization, no test access, static | `20261230T001734.343Z-2553565159` |
| SDK, unchecked | `20261230T001824.768Z-496133202` |
| Mixed: SDK for public modules, Cross for the others | `20261230T002119.671Z-1314472869` |
| Cross: no evolution, no test access, dynamic | `20261230T001514.783Z-3528882337` |
| Role: SDK for public modules, no evolution and `-disable-cmo` for the others | `20261230T004353.420Z-3370740743`, `20261230T005114.955Z-1245074335` |

| Million instructions per step | Release | Unchecked | SDK | SDK, unchecked | Mixed | Cross | Role |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Small | 5.26 | 5.15 | 4.78 | 4.74 | 4.27 | 4.35 | 4.25 / 4.26 |
| Large | 5.49 | 5.34 | 4.96 | 4.92 | 4.39 | 4.51 | 4.38 / 4.35 |
| Rows | 5.95 | 5.87 | 5.33 | 5.26 | 4.67 | 4.72 | 4.63 / 4.63 |
| Plain | 4.10 | 3.97 | 3.68 | 3.64 | 3.30 | 3.28 | 3.28 / 3.26 |
| Motion | 2.98 | 2.89 | 2.72 | 2.70 | 2.44 | 2.38 | 2.40 / 2.40 |
| Scroll | 8.54 | 8.21 | 7.55 | 7.47 | 6.23 | 6.25 | 6.20 / 6.22 |
| Geometric mean against Release | 1 | 0.972 | 0.900 | 0.891 | 0.791 | 0.795 | 0.785 / 0.784 |

**Role is the SDK's policy.** It uses 13% fewer instructions than the
policy it replaced and keeps library evolution where a client's compiler
reads an interface. The SDK's other modules reach clients only as objects
in its archive. Dropping exclusivity checks saved about 1% under the earlier
policy. Keep them.

| Callback to submission, p50 / p99 ms | Release | SDK | Role, second run |
| --- | ---: | ---: | ---: |
| Large text | 3.43 / 4.22 | 3.15 / 4.22 | 2.81 / 3.80 |
| Large move | 1.79 / 2.37 | 1.50 / 2.12 | 1.23 / 1.91 |
| Motion | 1.85 / 2.89 | 1.56 / 2.52 | 1.32 / 2.18 |
| Scroll move | 2.60 / 4.25 | 2.57 / 4.03 | 2.24 / 3.86 |

It still misses the Mac's submission targets of 1 ms for Motion and 2 ms
for text at p99.

#### Bodies that name a resilient type

An implementation module lays out the public frameworks' types directly.
Swift 6.4.4 asserts in its `CrossModuleOptimization` pass when it then
copies a body that uses one into the module's file (`createLoad` and
`createEnum`, `isLoadableOrOpaque`). Apple's compiler asserts too.

| Sharing mode of the implementation modules | SDK build | With test access |
| --- | --- | --- |
| `-enable-cmo-everything` | `Layers`, `RenderModel` and `TextBackend` fail | Not tried |
| `-cross-module-optimization` | Passes on every role | `ControlProtocol`, `Layers` and `RenderModel` fail |
| Default | Not tried | The same three and `CompositorInput` fail |
| `-disable-cmo` | Passes on every role | Passes, except `CompositorInput` |

`-cross-module-optimization` copies `public` bodies alone, so one new
`public` function could stop the SDK's build. It also inlines none of the
`package` functions these modules mostly declare, and measured no faster.
`CompositorInput` fails in the LLVM verifier for the
[recorded reason](#cross-module-optimization-across-native-frameworks)
and ships only in the desktop. Repeat the four modes after a toolchain
change.

**Sharing bodies alone did not help the six scenes.** Package
optimization, the public frameworks' mode, shares them without the faulty
pass. A trial compiled `RenderModel`, `FramePlanning`, `FrameExecution` and
`Renderer` that way. It needed one change to the sources: `RenderModel`
stores a lock from `BitmeadowSynchronization`, so one file imported that
module as `package`, with `-Wwarning UnusedImportAccess` because no
`package` declaration names it. In the Linux slice, calls into the four from
other modules fell from 1,733 sites to 1,147. Mac frames did not change.

| Mac display scenes, two runs each | Role | Sharing the four modules' bodies |
| --- | ---: | ---: |
| Instructions per step against Role's first run | 1 / 0.999 | 0.998 / 1.004 |
| Large text p50, ms | 2.75 / 2.81 | 2.89 / 2.98 |
| Scroll move p50, ms | 2.27 / 2.24 | 2.32 / 2.28 |

The trial ran as `20261230T010156.911Z-2019742225` and
`20261230T010347.874Z-2644676400`. It would also make each body edit in the
four recompile the modules above them, so the SDK keeps `-disable-cmo`. Try
it again only when a profile shows time in small functions called across a
boundary.

**That trial did not cover generic types.** Its archive still called
`LayerIndex`'s unspecialized subscript at 38 sites in `FramePlanning`. A small
generic container, declared in one module and used from another, shows why:

| How the container is declared | Its module's optimization | Specialized by the client |
| --- | --- | --- |
| `package` | Role, or everything shared | No |
| `package`, `@inlinable` or `@export(implementation)` | Role | No |
| `package` | Package | Only in part |
| `package`, `@inlinable` | Package | Yes |
| `public`, `@inlinable` | Role | Yes |

The optimizer's remark for each "No" is that the definition is not visible.
Swift 6.4.4 writes a `package` body into the module only under package
optimization. `public` is reserved for the public frameworks, so declare a
hot generic type's user beside the type when its records allow it. A profile
[found such a type](../frameworks/ui/native-layout-qualification.md#mac-core-placement).

#### What qualified it

The slices of Linux, macOS and Windows build, the last one with the Linux
host's compiler. The Linux and macOS interface reports match their
baselines. On Linux, plain SwiftPM built and ran a client of every facade,
and built the UI basics sample, against the packaged archive. The whole
Mac display lane passed. The pixel suites need test access, so a local
configuration added it: edited and fresh scenes matched on Metal, with its
API and GPU validation, in `20261230T004539.433Z-339309420` and on Vulkan in
`20261230T004702.917Z-3235290136`. That Vulkan run compiled `CompositorInput`
and `LinuxPrimitives` with `-cross-module-optimization`. Both runs kept
`BitmeadowGPUView` resilient for a test helper that reads its storage.

Changing one private function body in `RenderModel` recompiled that module
and packaged the slice again. The other 88 tasks were reused
(`20261230T004951.131Z-1290070189`).

#### Time at module boundaries

Direct call samples show where to investigate. They miss costs such as
temporary allocations in the caller and lost generic specialization.
Time Profiler recorded the six scenes in the `sdk` configuration
while `20261230T004714.573Z-959402987` ran. The table counts samples whose
innermost function of ours was called from another module, with the Swift
runtime's work beneath it. That includes the function's own work, which a
merge would keep.

| Share of the thread | Render | Main |
| --- | ---: | ---: |
| Every module boundary | 9.1% | 5.2% |
| The same without the runtime's work | 5.1% | 3.2% |
| Among `RenderModel`, `FramePlanning` and `FrameExecution` | 3.5% | — |
| Largest single function | 0.33% | 0.21% |

To repeat it, record with `xctrace record --template "Time Profiler"
--all-processes` during the lane, export the `time-profile` table and
resolve each address against `nm -n` of the fixture. The mangled name gives
the module. Check suspected costs with a focused change to the caller
and a build that combines the two modules.

#### Rendering module experiments

**December 31, 2026.** These workloads kept the SDK module boundaries.
The most promising lead was how planning uses the generic layer index.
The [resize trace](#model-and-planning-in-one-module) then combined model
and planning. `FramePlanning` below names the planner's former module.

**Scope.** At `a9145be6e`, Collider declared 290 first-party modules,
including 142 Swift libraries. Of the 119 libraries outside validation,
33 were public. Count declared direct imports across all targets once
per importing library. Then inspect target closures with `collider graph`
for Bitmeadow on macOS, Linux and Windows and AndroidJNI on Android.

| Module | Direct library clients outside validation | Constraint |
| --- | ---: | --- |
| RenderModel | 23 | AppHostBundle, RenderHost and the shell use model data independently of planning. |
| FramePlanning | 10 | CompositorWaylandRuntime imports planning without execution. |
| FrameExecution | 14 | Execution introduces Tracy, outside the model domain. |
| CompositionMetal / CompositionVulkan | 1 each | Both isolate composition from the C++ painting dependency. |
| RendererMetal / RendererVulkan | 2 / 6 | Native presentation also uses renderer services. Vulkan has platform-specific imports and exclusions. |

Keep the public UI, layer and presentation contracts distinct. They have
26, 18 and 17 direct library clients respectively. Merging execution into
the model would bring instrumentation into the model dependency closure.
Test the two adjacent core boundaries separately. For each experiment,
combine the Swift sources in one compile, remove the absorbed imports
from the Mac fixture closure and keep the public frameworks intact.
These temporary configurations qualify only that workload.

**Runtime comparison.** Use the Mac display lane's `aTableChanges`,
`mutationToPresentation` and `scrollAfterIdle` with ordinary desktop load,
automatic clocks and no competing builds. Studio used M2 Ultra at
5120 × 2880 and 120 Hz. Air used M5 at 2560 × 1664 and 60 Hz. The first
three metrics are million process instructions per step. Six scenes is
the geometric mean of Small, Large, Rows, Plain, Motion and Scroll with
equal weight. Scroll p99 is callback to submit across all 720 edits.
Use the linked Mac fixture's file length, excluding its dSYM.

| Build | Table | Six scenes | Scroll | Scroll p99 ms | Fixture bytes | Run |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| Current | 20.51 | 3.572 | 5.690 | 3.41 | 37260432 | `20261231T195807.437Z-1320485258` |
| Package optimization | 20.82 | 3.577 | 5.736 | 3.42 | 37279472 | `20261231T200554.462Z-808607483` |
| Planning + execution | 20.55 | 3.552 | 5.706 | 3.41 | 37262000 | `20261231T200802.096Z-1592158866` |
| Model + planning | 19.66 | 3.454 | 5.379 | 3.29 | 37275472 | `20261231T200945.891Z-4024489315` |
| Metal combined | 19.93 | 3.530 | 5.658 | 3.45 | 37239664 | `20261231T201118.865Z-3770202578` |
| Local index | 19.79 | 3.503 | 5.425 | 3.36 | 37297232 | `20261231T201229.784Z-325925459` |
| Current repeat | 19.93 | 3.570 | 5.677 | 3.46 | 37260432 | `20261231T201355.208Z-2553918025` |
| Model + planning repeat | 19.72 | 3.481 | 5.370 | 3.27 | 37275472 | `20261231T201556.504Z-3035859486` |
| Inline lookup | 19.97 | 3.569 | 5.627 | 3.57 | 37257760 | `20261231T201939.774Z-1581071127` |
| Air current | 19.51 | 3.388 | 5.333 | 2.16 | 37260432 | `20261231T201356.033Z-2616623674` |
| Air model + planning | 19.30 | 3.305 | 5.003 | 2.00 | 37275472 | `20261231T201538.511Z-1783624627` |

The current repeat forced the six private compiles with an unused
conditional definition. The other first-party libraries retained their
normal settings. The package optimization trial selected FramePlanning,
FrameExecution and CompositionMetal. The Metal trial combined
CompositionMetal, RendererMetal and PaintingMetal under PaintingMetal
with its C++ import mode.

**Where specialization matters.** Model plus planning reduced Scroll
instructions by 5–6% on both Macs. On Studio the six-scene mean fell
2.5–3.3%. The table's two controls differed by 2.8% themselves. On Air
the median for 360-label edits went from 8.17 to 7.96 ms. Eight and
three of 31 respectively exceeded the 8.33 ms comparison point, which
is half that display's period. These samples do not establish a
general latency improvement.

Inspect the linked fixture with `nm` and `xcrun swift-demangle`.
Combining model and planning emitted dedicated `LayerIndex.Page.lookup`
functions for CompiledLayer, RenderClip and optional DrawnAppearance.
The control had none of those three specializations. Two further trials
kept the existing modules.

- Local index used a temporary copy of the generic index for planning's
  three record types, omitting snapshot capture. It recovered most of
  the scroll instruction savings. Do not maintain a second index.
- Inline lookup used package optimization for RenderModel and exposed
  the page storage within the package. Mark the getter, recursive lookup
  and its bit, offset and prefix helpers `@inlinable`. The lock import
  required the diagnostic exception described above. This emitted all
  three specializations but barely changed the six-scene instruction
  count. Look at updates and the surrounding callers as well as reads.

**Build cost.** Rebuild only the affected modules with warm prerequisites.
On Studio, execution of the six separate compiles took 11.8, 12.7 and
12.0 s for model, planning and execution and 2.4, 2.5 and 2.4 s for
composition, renderer and painting. Model plus planning took 23.5 s,
planning plus execution 22.9 s and combined Metal 5.5 s. These are task
times, not a clean checkout build or a sum along a serial critical path.

Change `let levels = levels` to `let levels = self.levels` in
`GaussianBlur.steps` and build `framework.MacHostFixtureApp.sdk.macos-arm64`.
With separate modules the build took 14.95 s, 11.5 s in planning
(`20261231T201809.439Z-1279685994`). With model and planning combined it
took 26.44 s, 22.4 s in the combined module
(`20261231T201730.002Z-1759424217`). Both executed just the edited
module and the fixture link. This isolates recompilation cost without
changing behavior.

**Linux check.** Run the same three tests on `session-seat.linux-x86_64`
with the RTX 4090 driving HDMI-A-2 at 3840 × 2160, fixed 120 Hz.
Use ordinary desktop load, automatic clocks and no competing builds.
The fixture uses release shared libraries. The compositor links statically.
Process instruction counters were unavailable. Report process CPU time
per submission for the six scenes (geometric mean) and Scroll. Table
times measure callback to submit. Scroll starts at the edit because an
idle gap can precede it in the callback interval. Presentation times
were estimated.

| Build | Table median / p99 ms | 360 labels median ms | Six scenes µs | Scroll µs | Scroll edit to submit p99 ms | Run |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| Current | 3.08 / 4.58 | 4.17 | 808 | 1193 | 1.29 | `20261231T202152.718Z-3909407260` |
| Vulkan combined | 3.04 / 5.17 | 4.00 | 816 | 1223 | 1.17 | `20261231T202307.402Z-1904735233` |
| Model + planning | 2.91 / 7.31 | 3.64 | 859 | 1199 | 1.78 | `20261231T202642.441Z-3760445677` |

All three runs passed. The compositor counted one missed deadline in
Motion and two in Scroll with model plus planning, zero in the other
two runs. One launch per configuration cannot attribute these misses
or the mixed timing changes to the module layout.

Combining composition, renderer and painting reduced their summed
Vulkan library size from 4,938,840 to 4,684,152 bytes. Combining model
and planning reduced their total from 7,779,776 to 7,578,112 bytes.
These include symbols. The latter also exposed planning's `LogicalRect`
to a model client. Two references in `RouterWindowDriver.swift` needed
explicit `CompositorServer.LogicalRect` qualification.

**Decision.** Keep the compiler settings. Edits and scrolling alone did
not justify changing the module graph. Measure `LayerIndex` mutation and
the surrounding work in `CompiledScene.update` and `RetainedPlan`
separately. Compare a focused change against both the local index and
the unchanged build before exposing storage.

#### Model and planning in one module

`RenderModel` holds the planner, under `Planning/`. A resize trace showed
what the former boundary cost when every layer moves.

**Why resize differs.** The workloads above change a few records a step.
A resize compiles and plans all 1,920 layers, so each lookup in the
model's generic tables runs once per layer. A planner compiled without
those bodies calls `LayerIndex.Page.lookup` and `LayerTable.withGeometry`
unspecialized and builds their generic metadata at run time.

**Method.** January 1, 2027 UTC, at `913aa4a57`. Run
[`resizeRender`](../frameworks/ui/native-layout-qualification.md#resize-render-cost-profile)
on Linux under Callgrind as that record describes. Compare two builds
with test access. Deployed shares bodies across modules. The second is a
temporary local configuration that emulates the SDK's policy on Linux:
the deployed settings, with `-disable-cmo` in place of
`-cross-module-optimization` for each non-public library under
`frameworks/` and `backends/`. Count instructions inside the render call
over 80 steps. Exclude the NVIDIA driver's completion poll, which spins
only under Valgrind.

| Million instructions per step | Following target | Fixed target | Run |
| --- | ---: | ---: | --- |
| Deployed, separate modules | 55.16 | 79.22 | `20270101T043622.369Z-3742207418` |
| Deployed, combined | 54.58 | 78.59 | `20270101T044737.150Z-1826257055` |
| No shared bodies, separate modules | 74.66 | 99.08 | `20270101T043419.064Z-3596047526` |
| No shared bodies, combined | 54.61 | 78.59 | `20270101T044625.590Z-2241102769` |

Without shared bodies the boundary cost 37% more render instructions
with a following target and 26% more with a fixed one. Combining the
modules removed all of it. The deployed build changed by 1%.

| No shared bodies, following target | Separate | Combined |
| --- | ---: | ---: |
| Scene compilation | 17.77 | 5.17 |
| Planning | 27.57 | 20.98 |
| Damage and repair | 9.56 | 8.75 |
| Run-time generic metadata, whole step | 13.67 | 2.39 |
| Unspecialized generic code, whole step | 1.96 | 0.51 |

**Limits.** The Linux configuration emulates the SDK's sharing mode. It
keeps Linux's static runtime and cross-module optimization everywhere
else. The Studio measurement below uses the SDK build itself.

**Studio, SDK build.** January 1, 2027 UTC, M2 Ultra, macOS 27.4
(26D5036l), 5120 × 2880 at 120 Hz with 2× backing, Low Power Mode off,
ordinary desktop load. Compare `913aa4a57` with `e88d0cef3` in the Mac
display lane's `denseResize`. The stock test submits one or two
intermediate sizes a launch, so a temporary addition to the fixture grew
the 1,920-label window from 800 × 600 to 960 × 720 points and back in
80 steps of 4 × 3 points, 50 ms apart. A temporary
[frame probe](../../frameworks/presentation/Sources/BitmeadowPresentation/WindowFrameProbe.swift)
recorded each submission's work. Every one compiled 1,927 layers, planned
1,926 operations, reused no plan and repainted nothing. Three launches
of each build alternated.

| Median ms per submission | Separate modules | Combined | Change |
| --- | ---: | ---: | ---: |
| Render thread CPU, render entry to submission | 8.55 | 7.21 | −15.6% |
| Scene compilation | 1.91 | 0.91 | −52% |
| Planning | 2.19 | 1.84 | −16% |
| Damage and repair | 1.02 | 0.97 | −4% |
| Paint resolution | 2.36 | 2.42 | +3% |
| Composition | 0.53 | 0.52 | −1% |
| Submission | 0.35 | 0.35 | +1% |
| Scene publication, main thread | 1.70 | 1.72 | +1% |
| Samples | 231 | 235 | |

The three launches' medians were 8.50, 8.54 and 8.60 ms before and 7.21,
7.21 and 7.23 ms after. The stages are wall times. The second launch
before failed the stock test's intermediate capture check after its
samples were recorded. Before:
`20270101T051709.916Z-797593407`, `20270101T051831.022Z-3752967169`,
`20270101T051910.507Z-432966929`. After:
`20270101T051757.851Z-295030292`, `20270101T051850.835Z-2642572644`,
`20270101T051930.397Z-121187428`. To repeat it, install a probe through
`WindowFrameProbe.capture` around the stepped resize and print each
submission's `Work` after the motion ends.

**Cost.** The module compiles 51 files as one unit, so an edit to the
planner or the model recompiles both, as the build cost above measured.
The model's Linux closure grows from five modules to eight with
`BitmeadowGeometry`, `BitmeadowPresentation` and `BitmeadowWindowing`.
`FrameExecution` stays separate. It brings Tracy, outside the model
domain, and its calls into the model accounted for 1.1 of the 19.5
million instructions.

**Repeat.** Add the flag change above to a copy of the deployed test
configuration in `compilation` and give it a lane. Run both lanes with
`--filter gpuDRM_resizeRender`, then count each lane's test program
under Callgrind. Repeat after a toolchain change, and before separating
a generic container from the code that walks it.

### Swift frontend comparison

Run `collider --go-tool test ./internal/winroot -run Frontend -count=1 -v`
from `collider/`. The Windows host suite runs after role setup inside
the existing Windows check. On Linux, provision the compile trees first.
The cross case uses a locally provisioned Windows toolchain and skips
when absent. A cross result cannot qualify the Windows host.

[Native Windows](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51738452624/job/159943700386)
matched all seven library outputs in SDK and release mode inside the
AppContainer. The same initial comparison passed on Linux for native
and Windows targets. These small fixtures do not reproduce BitmeadowUI
under contention.

The [comparison](../../collider/internal/winroot/frontend_test.go)
gives the pinned driver and standalone frontend separate clean directories,
module caches and a generated C header. Compare the object, binary module,
documentation, ABI descriptor and three interfaces byte for byte.
Use the SDK's combined package optimization and release's separate module
emission. Require a package client to type check on both sides. Reject
missing input and a malformed source. Inject a missing type into each
interface to check frontend verification severity. Public and private
checks reject it and the package check warns. Preserve option order in
serialized interface flags. A debug prefix map splits on the first
equals sign. Check checkout paths before attributing differences to code
generation.

Expand a response file larger than 32 KiB with a quoted Unicode source
name and require its first and last defines. The Linux host exercises
Observation macro expansion for both targets with host plugins. Check
the exact active imports independently of the output comparisons.
An external package must fail to reach the package method. Count a
negative test only when the compiler exits with status 1 and the expected
diagnostic. The process supervisor bounds silence and owns cancellation.

Compare the real frameworks from `collider/` on the host that builds them:

```sh
collider --go-tool test ./internal/framework -run TestFrontendProducts -count=1 -v -timeout 20m \
  -frontend "framework.BitmeadowUI.sdk.linux-x86_64 framework.BitmeadowUI.release.linux-x86_64"
```

The [product comparison](../../collider/internal/framework/frontend_test.go)
builds the named tasks and everything they import twice through the
planner, with the driver and then with the
[lowered frontend commands](../../collider/internal/framework/lowering_test.go).
Each side has its own account and module cache, and runs as a reproduction:
every output must match the other side's and the attested product. The
lowering rejects an option it does not know. Its commands must equal the
jobs the pinned driver prints, argument for argument, on the host that runs
them. `-frontend-trials` repeats the pair in alternating order.
`-frontend-control` runs the driver on both sides, which measures noise.
`-frontend-untrusted` compares the two compilers alone, for a target the
store holds no products of. An output of a task without a Swift compile
that differs is reported and fails neither compiler. `-frontend-alone`
builds the frontends' side only, against the attested products, where the
driver may not finish. For native Windows dispatch `reproduce.yml` with
`trial=windows-frontend`, which runs that mode.

[Run 51771547433](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51771547433)
rebuilt both BitmeadowUI variants four ways in one account on native Windows
on 2026-12-25. The compile times are those of the actions, because a task's
own time includes its wait for the other variant.

| Build | Release compile (s) | SDK compile (s) | Executed |
| --- | --- | --- | --- |
| Cold | 155.2 | 150.5 | Both, matching the stored products |
| Private edit | 144.7 | 144.1 | Both, and nothing else |
| Unchanged | | | Nothing |
| Warm | 143.1 | 144.2 | Both, matching the stored products |

The compiles never overlapped, and at least 12,054 MiB of memory stayed
free. One sample of each cannot establish a difference between them. An
edit costs a whole compile, because each variant is one module compiled
whole.

| Host and target | Selection | Result on 2026-12-25 |
| --- | --- | --- |
| Linux | BitmeadowUI SDK and release with their imports | All 122 outputs agree with each other and the trusted products. Every lowered command equals the driver's job |
| Linux to Windows | All 172 framework tasks that the SDK slice, the three fixture applications and the GPUView suite read, in the SDK and both deployed configurations | All 625 outputs agree with each other and with the production build, whose seven Proton lanes pass. Every lowered command equals the driver's job. The store holds no products of this target |
| Native Windows | BitmeadowUI SDK and release with their imports | All 108 outputs of the frontends match the trusted products, and every command equals the driver's job, in [run 51751647504](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51751647504). The formerly stalled SDK compile took 154 s |
| Native Windows | All 102 framework tasks of the SDK and release configurations, the WindowsTranslationTests suite among them | All 295 outputs match the trusted products, and every command equals the driver's job, in [run 51835969115](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51835969115) |
| Linux | Every task of the release, SDK, deployed and three sanitizer configurations, with the libraries on frontends | All 3,494 outputs agree with each other and with the products CI stored before the change. Every lowered command equals the driver's job |
| Linux | All 127 program and test suite compiles of the release, deployed and three sanitizer configurations, with their imports | All 2,475 outputs agree with each other and with the production build, and again from a checkout below `/tmp`. Every lowered command equals the driver's job |
| Linux | Every framework task of the debug and the release Tracy configurations, 93 programs and suites in each | All 1,030 outputs of each configuration agree with each other. Every lowered command equals the driver's job. CI stores neither configuration |
| macOS | Every framework task of the release and SDK configurations, 27 programs and suites among them | All 640 outputs agree with each other. Every lowered command equals the driver's job |
| macOS | Every framework task of the debug configuration | All 396 outputs agree with each other. Every lowered command equals the driver's job. CI does not store this configuration |
| Linux and macOS | Every framework task of the debug configuration again on 2026-12-26, once its libraries compiled each source apart | All 1,030 Linux and 448 macOS outputs agree with each other. Every lowered command equals the driver's job |

Every library, program and test suite built for Linux, macOS and Windows
[compiles through these frontends](../../collider/internal/framework/frontend.go)
in production. `TestEveryModuleHasALowering` finds a declared option
without a lowering on any host. It covers two kinds of configuration whose
products were not compared: link-time optimization, a local experiment, and Tracy
on macOS. Only `collider run --profile` builds with Tracy, on Linux. On
macOS neither compiler gets that far, because the SDK deprecates the
`sprintf` that Tracy's client calls and the bridge treats warnings as
errors. `-frontend-configuration` selects the debug or a Tracy
configuration. Compare either kind before a product is built with it.

Android and the web [keep the driver](collider-architecture.md#frameworks).
On the Ubuntu workstation, starting each web module once those it reads
were built took the compiles of `web.frameworks` from 80.9 s to 52.9 s with
the same tree, one run of each. The BitmeadowUI compile is 47 s of what
remains. In `android.swift-java`, `SwiftJava` takes 41.2 s of the 46.7 s
its three modules take.

A library without library evolution takes a different path through the
driver: an optimized one writes its object and module in one job, with
default cross-module optimization unless the command asks for more, and
none describes an ABI. On macOS the driver writes an empty descriptor for
such a module all the same. The third-party packages and the deployed
configuration compile this way.

The change that moved Linux also left the ABI descriptor out of module
archives and gave Linux compiles a relative directory. Against the stored
products, 414 module archives lost only that descriptor. Of the 1,583
archives that differ, 1,415 were held locally and compared: the rest of
their differences are debug records, and the runtime search paths that
name a rebuilt library by its digest. The Windows job of
[run 51754308448](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51754308448)
built the first such products. Across the 104 tasks that build the Windows
frameworks, all 295 outputs equal those the driver built at `91947bd88`,
and 293 of them are held under new keys.
[Run 51758683296](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51758683296)
then repeated the frontend side of all of them on a fresh native runner
and matched every output and driver command. To repeat the comparison
after a recipe change, write `collider plan --results` for
`framework.*windows-x86_64` at both revisions and compare each output's
digest by task and slot. The driver side of the
[first native trial](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51747077098)
compiled BitmeadowUI's release variant in 168 s and was cancelled with the
SDK variant still running after 1,173 s. Both ran at once there, because
the trial named no job, and no process samples survive.

The Linux baseline builds both BitmeadowUI variants side by side, with
their imports, six times per side in alternating order. Noise is the
median absolute paired difference of six pairs with the driver on both
sides. Savings are the driver's figure less the frontends', with their
95% sign interval. The Ubuntu workstation ran a desktop session and
light background work throughout.

| BitmeadowUI compile | Driver | Frontends | Noise | Median saving | Interval |
| --- | --- | --- | --- | --- | --- |
| Release, wall (s) | 48.93 | 46.99 | 0.10 | 2.20 | 1.03 to 2.74 |
| Release, CPU (s) | 48.92 | 49.24 | 0.10 | -0.04 | -1.26 to 0.48 |
| SDK, wall (s) | 47.74 | 47.58 | 0.09 | 0.52 | -0.77 to 1.15 |
| SDK, CPU (s) | 47.73 | 48.05 | 0.09 | 0.06 | -1.24 to 0.65 |

Each variant's largest process peaked at 846 to 850 MiB on either side.
Release finishes sooner because its actions overlap. The SDK gain is
not established, and neither variant uses less processor time. These
trials cover complete compiles on an uncontended Linux host.

The same trial on the Mac Studio, under the declared Xcode, agreed on all
135 outputs in every pair. Six pairs with the driver on both sides give
its noise:

| BitmeadowUI compile on macOS | Driver | Frontends | Noise | Median saving | Interval |
| --- | --- | --- | --- | --- | --- |
| Release, wall (s) | 44.28 | 41.96 | 0.05 | 2.35 | 1.82 to 2.59 |
| Release, CPU (s) | 44.26 | 44.40 | 0.02 | -0.11 | -0.85 to 0.12 |
| Release, peak (MiB) | 1,971 | 1,993 | 24.9 | -19.8 | -57.3 to -1.3 |
| SDK, wall (s) | 43.24 | 42.57 | 0.14 | 0.70 | 0.34 to 0.94 |
| SDK, CPU (s) | 43.21 | 43.09 | 0.14 | 0.15 | -0.21 to 0.81 |
| SDK, peak (MiB) | 1,887 | 1,898 | 17.3 | -28.0 | -63.6 to 41.9 |

Neither peak is a regression: the release difference is smaller than its
noise, and the SDK interval includes zero.

`TestFrontendEdits` rebuilds the `-frontend` selection after each kind of
edit, with every other result in place, and requires both compilers to
write the same outputs for sources no store holds. It edits the checkout
it runs in, so give it a worktree of its own:

```sh
collider --go-tool test ./internal/framework -run TestFrontendEdits -count=1 -v -timeout 120m \
  -frontend-edits . -frontend-trials 6 \
  -frontend "framework.BitmeadowUI.sdk.linux-x86_64 framework.BitmeadowUI.release.linux-x86_64"
```

Six pairs on the same workstation, after one uncounted pair, agreed on all
122 outputs after every edit. Elapsed time covers the whole build, from
planning to its last output:

| Edit | Executed tasks | Driver (s) | Frontends (s) | Median saving | Interval |
| --- | --- | --- | --- | --- | --- |
| None | 0 | 0.47 | 0.49 | -0.03 | -0.07 to 0.00 |
| Private body, BitmeadowUI | 2 | 48.75 | 47.21 | 1.48 | 0.97 to 1.68 |
| Private body, BitmeadowGeometry | 7 | 47.41 | 46.73 | 0.68 | 0.64 to 0.75 |
| Serialized body, BitmeadowGeometry | 12 | 51.39 | 49.25 | 2.16 | 1.95 to 2.34 |
| Public interface, BitmeadowGeometry | 12 | 51.18 | 49.34 | 1.91 | 1.21 to 2.00 |

The frontends finish every edited build sooner, by more than the 0.1 s of
noise in a complete compile. No median processor time differs by more than
0.3 s. No compiler runs in the unedited build, so its difference belongs
to neither. Every edit costs a whole BitmeadowUI compile. A private body in
BitmeadowGeometry reaches the SDK variant because package optimization reads
the binary modules below it, and leaves the release variant, which reads
their interfaces.

`-frontend-edits` takes an expression that names the edits to make. Two
more trials of six pairs, on Linux's production recipe, agreed on every
output. The generated header is a Wayland protocol's in WaylandClientC,
with `sdk.slice.linux` and the release BitmeadowWindowClientHost selected.
Packaging selects `sdk.package.linux` after a new public function in
BitmeadowUI. An unused private one does not reach the package, because the
optimizer drops it and the library stays as it was:

| Edit | Executed tasks | Measure | Driver (s) | Frontends (s) | Median saving | Interval |
| --- | --- | --- | --- | --- | --- | --- |
| Generated header | 18 | Elapsed | 38.58 | 36.50 | 2.08 | 1.83 to 2.27 |
| Generated header | 18 | Swift processor time | 77.51 | 78.06 | -0.57 | -0.82 to -0.39 |
| SDK packaging | 18 | Elapsed | 61.64 | 59.17 | 2.48 | 2.43 to 2.51 |
| SDK packaging | 18 | Swift processor time | 64.84 | 64.63 | 0.24 | 0.15 to 0.32 |

Six pairs of the header edit with the driver on both sides differed by a
median 0.07 s elapsed and 0.15 s of processor time, so the 0.7% more
processor time the frontends take there is not noise.

The driver compiles a suite's batches one after another, and the frontends
overlap them. An edit to one UITests source shows the effect at its
largest. Each row is six pairs that agreed on every output, pinned with
`taskset` to one thread of each of the workstation's eight performance
cores, or to a single thread, where Collider runs one action at a time:

| Edit | Processors | Measure | Driver (s) | Frontends (s) | Median saving | Interval |
| --- | --- | --- | --- | --- | --- | --- |
| UITests source | Eight | Elapsed | 54.31 | 17.86 | 36.43 | 36.31 to 36.91 |
| UITests source | Eight | Swift processor time | 53.27 | 57.89 | -4.61 | -4.83 to -4.45 |
| UITests source | One | Elapsed | 57.27 | 57.19 | 0.07 | -0.04 to 0.21 |
| UITests source | One | Swift processor time | 56.19 | 56.14 | 0.01 | -0.05 to 0.16 |
| Generated header | Eight | Elapsed | 38.06 | 36.02 | 2.06 | 1.74 to 2.24 |
| Generated header | Eight | Swift processor time | 76.90 | 77.52 | -0.74 | -0.98 to -0.23 |
| Generated header | One | Elapsed | 78.52 | 77.83 | 0.77 | 0.61 to 1.08 |
| Generated header | One | Swift processor time | 75.68 | 75.14 | 0.55 | 0.52 to 0.56 |

Alone on a processor the frontends take no more time than the driver, so
they do no more work. The increase appears only while compiles overlap and
share the processor's caches, memory and clock. Across all 127 programs
and suites, built with their imports on every core of this workstation,
their compiles took 1,508 s of processor time instead of 1,195 s, because
overlap also moves work onto its slower cores.

The contended baseline adds `framework.Vulkan.release.linux-x86_64` and
`framework.CompositorServer.release.linux-x86_64` to that selection of
`TestFrontendProducts` and runs it under `taskset -c 0-3`, so Collider
sees four processors as on a hosted runner. Six pairs reproduced all 143
outputs on both sides. The first pair fills the module caches and audits
the frontends' commands, and is counted:

| Contended build | Driver (s) | Frontends (s) | Median saving | Interval |
| --- | --- | --- | --- | --- |
| Whole build, elapsed | 69.85 | 70.06 | -0.29 | -1.33 to 0.85 |
| BitmeadowUI release, wall | 58.38 | 55.58 | 2.39 | 0.70 to 3.34 |
| BitmeadowUI SDK, wall | 57.43 | 54.38 | 3.02 | 0.71 to 4.26 |
| Vulkan release, wall | 33.47 | 28.23 | 5.13 | 4.31 to 5.47 |

Large compiles finish sooner and the whole build does not: with every
processor busy, work that overlaps in one task displaces another's. Four
small tasks took longer from their first action to their last in every
pair: both variants of Layers, BitmeadowTextEditing for the SDK and
CompositorServerTypes. Their actions ran no longer than the driver's at
the median, and the difference went to waiting for a processor between
separate actions. Judge
a contended task by the time its actions run and by the elapsed time of
the whole build, because its own wall time includes that wait.

A direct frontend may replace the driver for a target when every output
matches, every command equals the driver's job on that host, and no
median wall, CPU or peak figure regresses past its noise with the
interval excluding zero. Where the frontends overlap work the driver runs
in turn, judge processor time with one processor, which counts the work
and not what sharing the hardware adds. The rule first counted any
increase. It changed when the trials above separated the two. Claim a
speedup only under the savings rule below. The [hosted limits](#hosted-job-selection) still apply.

A command's recorded usage covers everything it ran. On Linux the
supervisor adopts and reaps the processes a root leaves, and on Windows
it reads the job object's account. Records made before 2026-12-25 hold
the launcher's usage alone for a contained command. Linux starts a child
with its parent's peak, so a Linux peak is never below Collider's own
resident size at the time: tasks that all report one figure show that
floor.

| Operation | Production inputs and outputs to preserve | Current evidence |
| --- | --- | --- |
| SDK library | Package optimization, one object and module together, three visibility levels, docs and ABI | Differential fixture for both emission and verification |
| Release library | Optimized object, separate module with test access, same interface set | Differential fixture, plus [Linux reproduction](#linux-compiler-reproduction) |
| Generated and native imports | Active source list, target conditions, module maps, scoped imports, explicit names | Generated header in the fixture, `TestCompilerImportEvidence` and `TestDirectImportsOnCachedEvidence` |
| Interface load | Shipped files and the public import closure in isolation | `TestPublicInterfaceRejectsImplementationImports` and the independently keyed public load task |
| Programs and tests | Primary files, entry point, batch membership, output map, sanitizer, debugger module, object or bitcode per source | `TestProgramsShareTheirSourcesOut`, the [comparison](#swift-frontend-comparison) of every Linux program and suite, and the driver control in `TestReproduceFrameworkObjects` |
| Debug and link | Discard the unused library module wrapper. Preserve program debug inputs, autolink, runtime choice, native libraries and executable layout | Existing link and consumer checks. Keep the linker invocation independent |
| Store and interruption | Materialize only verified payloads, retain both sides on divergence, kill descendants on cancellation | `TestMaterializeCachedReusesVerifiedPayloadAndRejectsCorruption`, `TestAReproductionKeepsWhatDivergedAndJudgesEachTaskAlone`, `TestCancellationEscalatesForTermIgnoringGroup` and `TestSilentCommandStops` |

For each compiler update inspect `swiftc -driver-print-jobs` on the
actual host for every row. Check implicit target, SDK, deployment,
runtime, plugin and response file choices. Keep printed arguments local.
Match the fixture's effective jobs to the role's production recipe
before promoting any option. Compare the [resolved keys](#invalidation-matrix)
and [trusted reproduction](#reproduction-records) separately. The test
has no credentials or product-store client and cannot prove a trusted hit.

For matched performance trials use [build measurement](#measuring-a-build)
and the [role baseline](#role-replay-baseline). Freeze the role allocation,
selection, source and seed digests. Alternate driver first and candidate
first. Start with repeated driver controls. For each workload report
the median absolute paired difference as noise and the full range.
Require a positive lower bound on median savings above that noise using
a two-sided 95% sign interval over independent paired differences.
With fewer than six pairs record the interval as unbounded. Preserve
failures separately and reject any new stall or regression outside the
[hosted limits](#hosted-job-selection). A fixture run includes deliberate
errors and extra invocations. Its elapsed time cannot establish build
speed. Keep native Windows, Linux, cross-target and Mac results separate.

### Pipelined compiles

A consumer starts on a module while the module's object still compiles,
as [the architecture](collider-architecture.md) describes. Qualify a
change to it with three checks:

- `TestAClientStartsOnAModuleWhileItsObjectsCompile`,
  `TestALateFailureDiscardsWhatStartedOnTheModule`,
  `TestAnInterruptDiscardsWhatStartedOnTheModule`,
  `TestAClientReadsOnlyWhatItDeclares`,
  `TestALibraryHandsOnEveryEarlyOutput` and
  `TestALibraryReturnsWhatItHandedOn`, repeated under the race detector.
- Output digests of a release build equal to those of a build without it.
- A trace in which consumers' actions run during their import's compile.

On 2026-12-25 a complete Linux release build gave the 1022 outputs it
shared with the build before pipelining. The rebuild after a new public
function in BitmeadowUI executes 114 tasks. On the i9-13900KF, limited to
eight threads on separate performance cores:

| Order | Without | With | Interference |
| --- | --- | --- | --- |
| With first | 96.5 s | 60.1 s | A session lane held the machine during the build without |
| Without first | 85.1 s | 59.9 s | None |

Every pair gave 1025 identical outputs. The undisturbed pair is 30%
shorter at the same processor time, 317 s and 322 s: seven more actions
run beside the BitmeadowUI compile, which alone occupied the first 46 s
before. One undisturbed pair leaves the interval unbounded, so this shows
the overlap and its size, and does not meet the savings rule above.

A build that another checkout's exclusive lane interrupts measures that
lane: requests to be alone stop new actions at once, while the compile
already running continues. Discard such a run.

On 2026-12-26 the public-interface checks began to start on early
interfaces too. After a BitmeadowUI interface edit, the seven checks that
rebuild ran beside its compile and recorded the same imports. They had all
started when that compile ended and run for the build's last 10 s, beside
the links. Another checkout built during both runs, so their totals, 76.0 s
and 64.7 s, do not measure the saving.

The SDK's modules stay combined: one frontend writes the module and the
object. On the same date BitmeadowUI was given an optimizing frontend of its
own for the module, and the SDK rebuilt after an interface edit on the same
eight threads:

| BitmeadowUI | Rebuild | Processor time | Module ready | Object ready |
| --- | --- | --- | --- | --- |
| Combined | 70.1 s | 117 s | 52 s | 52 s |
| Split | 66.1 s | 125 s | 15 s | 49 s |

Another checkout built during the combined run, which can only have
flattered the split. Six consumers started early, but each is combined
itself and hands nothing on until BitmeadowUI has ended, so the chain behind
them waited as before. Splitting every module would free that chain, at
about 85 s more processor time in a complete SDK build. It also gave 14 of
295 outputs different debug information, which is unexplained. Measure
again if an SDK build becomes what a hosted run waits for.

Ready work runs in the order of how much depends on it, not of how long it
takes. No order finishes a job sooner than its longest chain of work, or
than all its work spread over its slots. In the
[hosted run](https://github.com/bitmeadowhq/bitmeadow/actions/runs/52042159008)
of an ordinary push, the job that ended last was the Linux tests: 759 s,
with a longest chain of 223 s and 668 s of work for each of its four slots,
which were all busy for 660 s. A better order could save it at most 91 s.
Measure again when a job's longest chain approaches its elapsed time.

### Compile plans

A framework compile keys on [its plan](collider-architecture.md#compile-plans)
and the code that executes plans. Qualify a change to either with these
checks:

- `TestInvalidationMatrix` holds what each kind of edit reaches, and
  `TestCatalogKeys` holds it on the real modules.
- `TestEveryModuleHasALowering` derives every compile's plan for every role
  on any host and refuses a path that only one host has.
- `TestCatalogKeys/CompileArguments` derives each plan again from the
  sources its key holds. `collider affected` finds what a compile was at the
  base that way, so a source added or removed since does not make every
  importer count as changed.
- The tests of `internal/compile` run plans against a stub host.
- After a change to the plan's form or its executor, build every framework
  and compare each output with the build before by task and slot, through
  the `--results` of both. A change that moves keys alone moves no output.

On 2026-12-26 the change to plans gave every task a new key. A complete
build of the Linux frameworks in every configuration, 1,570 tasks, gave the
same 3,494 outputs as before. A macOS release build of 197 tasks gave the
448 outputs that CI had attested. In that Linux build, compiles took
6,660 s of the frameworks' 8,220 s of processor time. An edit to the code
that derives plans or links repeated all of it before.

The public-interface checks moved to plans next. The 62 checks of the Linux
release and SDK builds and the 24 of the macOS release build recorded the
same imports as before. The records of a hosted run that rebuilt everything
show what an edit to that code still repeats, and what it no longer does:

| Work | Processor time in the hosted run | After such an edit |
| --- | --- | --- |
| Framework compiles | 8,127 s | Those whose plan changes |
| Public-interface checks | 2,153 s, 566 s of it in sanitizer builds, which no longer have any | Those whose plan changes |
| Test lanes | 406 s | All |
| Links | 258 s | All |

That run's Windows job was cancelled before its last modules, so its Windows
share is low.

A plan adds to what a run records: the inputs of the 1,565 framework tasks
grew from 13 MB to 18 MB, and the largest plan is 65 KB.

### Local iteration

Compare a warm unchanged command, a fully cached lane and the same
executable with a new selection. Separate launcher time from the trace.
Keep the [UI body and test edits](#local-edits-and-the-compilers-own-reuse)
and shared interface invalidation checks as controls. Compare identical
selections with `collider report --trials`. For an edit, compare the plan,
resolved keys and actual compiles, links and rerun lanes.

On the Linux workstation on December 27, 2026, under ordinary load
(one-minute load average about 2), a debug FrameDrawsTests selection
reused 28 tasks and built the test objects and executable before testing
in 6.908 seconds overall. Reusing all 31 tasks still took 1.516 seconds
inside Collider and 1.921 seconds including launch. Remote lookups ran
along the dependency path for debug products. An edit confined to Collider
selected zero native lanes in 0.853 seconds including launch.

With the same 30 prerequisites cached, the frame-store matrix alone ran
in 14.834 seconds. Every other FrameExecutionTests case together took
0.463 seconds. The instrumented FrameStoresTests executable took 14.996
seconds, of which 11.3 seconds had only the matrix open and 3.7 seconds
overlapped another test. These selections differ and do not measure
instrumentation overhead. Keep per-case durations unknown when only
the function reports completion.

#### Warm iteration budgets

Measure invocation through exit, including the launcher and any separate
comparison build. Use at least three matched trials after priming the
dependencies. Report the median, range and maximum minus minimum. Compare
the individual build and test traces with `collider report --trials`.
A selection with no tasks can exit without a trace. Separate cold builds,
remote restores and contention. Investigate changes in selection, reuse
and the critical path before changing these targets. Never assert them
in tests.

Linux x86_64, Core i9-13900KF, December 27, 2026, ordinary shared load
(one-minute average 0.77–1.87). Each row covers three warm debug runs
in seconds.

| Workflow | Target | Median | Range | Spread |
| --- | ---: | ---: | ---: | ---: |
| Clean checkout, no affected lanes | <1 | 0.358 | 0.358–0.455 | 0.097 |
| Fully cached focused lane | <1 | 0.483 | 0.462–0.489 | 0.027 |
| Fresh unit test, executable ready | <2 | 0.757 | 0.743–0.777 | 0.034 |
| Rendering body edit through unit tests | <5 | 4.752 | 4.626–4.828 | 0.202 |
| Integration test edit through execution | <10 | 5.445 | 5.442–5.482 | 0.040 |

Reproduce the selections as follows.

1. Run `collider test --changed --debug` with a clean checkout.
2. Prime and repeat
   `collider test FrameExecutionTests.linux-x86_64 --debug --skip FrameStoresTests/aFrameShowsItsSceneWhateverItsImagesDo`.
   All 31 tasks hit. Resolution took 67–71 ms inside Collider after
   removing remote queries for unpublished debug products.
3. Run `collider test FrameExecutionTests.linux-x86_64 --debug --filter movingPaintingsMatchARedraw --seed 7001`.
   Use a fresh seed per trial to change the result key while retaining
   all 30 prerequisites. The regression uses a fixed internal sequence.
4. Vary the equivalent row offset expression in PlaneColorConversion.swift
   and run `collider test --changed --debug` after each edit. Keep the
   interface unchanged. The comparison reused 13 tasks and executed one.
   The test run reused 28 and executed three. Typing the conversion row
   explicitly removed a 2.92-second expression type check. The affected
   compile fell from about 4.5 to 1.6 seconds.
5. Repeat with equivalent offset edits in LinuxHostIntegrationTests'
   PresentedPath.swift. Require fresh compilation, link and execution.
   Each trial reused 225 cached and four verified results. Count edits
   that produce identical objects and reuse the test result separately.

Restore the source after the trials. For first failure, inject a compiler
diagnostic beside a slow sibling in Collider's execution tests. Require
the diagnostic on receipt before the sibling finishes. Check that local
iteration preserves the failure and releases resources. Explicit lanes
must still collect independent failures.

#### Comprehensive coverage

Track explicit lanes separately. The original five-lane frame-graph
command took 464.3 seconds. DRM occupied about 440 seconds on the
critical path, including 358.4 in Linux host integration. Headless ran
concurrently. The first failing suite reported within 27 seconds.
These command records explain the wait. They cannot qualify display
performance.

The same five explicit debug lanes passed in 259.5 seconds with 257
cached tasks, four verified hits and nine executions. The Linux host
integration action still took 177 seconds. Cache state and concurrent
work differed between runs. Use the focused trials above to judge the
edit path. The full Linux run covered 148 frame execution functions
(147 in the focused run), 104 frame planning and 111 render model.
All four DRM executables passed. Headless retained two known rounded
mask issues. The full frame execution lane also passed on macOS arm64.

Check `movingPaintingsMatchARedraw` with `--repeat 2` in a fresh test
run. Expect two argument sets, two repeats and zero unclosed functions
in `collider report`. Swift reports each repeated argument separately.

Keep the two-path redraw regression in the local selection. Run the
full FrameExecutionTests lane to exercise all 16 combinations. For Linux
host changes, check opaque and translucent motion, stray pixels beyond
the frame, and the idle-window case both alone and beside other clients.
Confirm that a failed client releases its seat for the next run. Keep
the renderer's warm-up per context. Sharing mutable devices across loss
and teardown tests would change their contract. The effect on physical
[window motion](../graphics/render-benchmarking.md#display-work)
and the cost of repeated device creation on that display remain unmeasured.

### Local edits and the compiler's own reuse

Measure what an edit costs from the edit to its test result:
`collider test --debug UITests.linux-x86_64` after a change to a function
body in BitmeadowUI. On 2026-12-26, on the i9-13900KF limited to eight threads
on separate performance cores, one run each:

| Build | BitmeadowUI compiles in | Edit to result |
| --- | --- | --- |
| Optimized | 50 s | 60.7 s |
| `--debug`, library compiled whole | 15.2 s | 30.2 s |
| `--debug`, each source its own object | 2.7 s | 18.7 s |

The suite's own run is 10 s to 12 s of each, so the last build had the
program linked 7 s after the edit. An edit to a UI test alone took 28.0 s,
because the suite's sources compile again in their four batches.

BitmeadowUI took 16 s of processor time either way on separate cores. Where
its frontends shared cores with each other they took 27 s.

The compiler's own ways to reuse work were tried on the same day, on the
same eight threads and outside Collider, with the options Collider compiles
those modules with:

| Mode | Module | Complete compile | After an edit to one file |
| --- | --- | --- | --- |
| Batches, as Collider runs them | UITests | 14.4 s | 14.4 s |
| `-cache-compile-job` with explicit modules | UITests | 13.1 s | 10.8 s |
| `-incremental` | UITests | 14.4 s | 0.7 s |
| `-incremental`, unoptimized | BitmeadowUI | 3.4 s | 1.4 s for a body, 3.4 s for a new declaration |

**The compile cache is not adopted.** It keys a job on every source the job
reads, and a frontend reads its whole module, so an edit to any file missed
in all eight jobs. Only an unchanged compile hit, in 0.2 s, and Collider
starts no such compile. The cache of that one suite took 191 MB. Try it
again when the compiler keys a job on less than its module.

**Incremental state is deferred.** It serves unoptimized code alone, since
the optimizer reads a module whole, so no hosted or published build gains.
Its default mode is also unsound where Collider would use it. A change to
BitmeadowUI's interface broke 15 calls in the UI tests, and `-incremental`
reported success from the objects it already had, where a clean compile
reported 15 errors. `-enable-incremental-imports` found the errors by
compiling every file again. What remains is an edit to a test alone, which
could save most of its suite's compile. It needs state that Collider
discards whenever an import, an option or the toolchain changes, and that
no key can describe. Reconsider it when that edit is what local work waits
for.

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

On Linux with Swift 6.4.4 the framework test also passed with
`-disable-incremental-llvm-codegen` removed. Test the output directory
independently. Compile one Swift file importing a C module with
`-O -wmo -g -parse-as-library -c`, a fixed module name, a debug prefix
map for the checkout and `-Xfrontend -no-clang-module-breadcrumbs`.
Keep the working directory, source, cache, module output and object
basename fixed. Vary only the absolute parent directory of `-o`.
Compare `cmp -l` offsets with `readelf -SW` (the former start at one).
The two objects differed only in the 16 bytes of `.swift_modhash`.
Adding `-Xfrontend -disable-incremental-llvm-codegen` made them identical.

The Linux whole-module BitmeadowUI compile gave the same result across
two output directories, including the 16 differing bytes with reuse
enabled. In the same directory, retaining the object
reduced an unchanged invocation from 47 to 28 seconds. Its modification
time stayed fixed. Changing one expression in Separator took 48 seconds
with either setting. These are individual compiler observations. Collider
already skips an unchanged compile and starts a miss with an empty output
directory. Revisit reuse if the build can retain independently reusable
units across real edits while preserving byte identity.

A hosted reproduction also catches a tool the key does not name. In
[run 50030209639](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50030209639)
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
[run 50036436783](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50036436783)
reproduced the hosted rebuild. The macOS tree kept its bytes under the new
key. To attribute such a difference, extract the same member from both
copies under the run's `differences/` directory, compare the objects byte
for byte and read `readelf -p .comment` from each.

A compiler can also differ from itself. In
[run 50556218680](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50556218680)
`framework.BitmeadowUI.sdk.macos-arm64` did not reproduce: one function of one
object held branches where the stored copy held conditional selects. About
one full compile in 16 differed. Swift's output before LLVM and the optimized
IR were identical over 96 runs each, so the difference arose in code
generation. LLVM's early if-conversion makes that choice, from a trace
estimate. On one fixed input, 9 of 100 runs differed with the pass and none
of 160 without it. The macOS Swift compiles turn it off, which
costs the public API benchmark nothing. Restore it when an Xcode's compiler
writes one output over as many runs. To find such a pass, repeat each half of
the compile, `-emit-irgen`, `-emit-ir` and then the code generator alone on
the saved IR, and read `-print-after-all` for the function that differs.

The Linux build relocates. A clone at another path, with a cache holding
only acquired sources, executed the full Linux selection to equal keys and
equal outputs apart from the benchmark measurements. A C compile names the
checkout's include directories relative to it, because Clang applies no
prefix map to the location of an UndefinedBehaviorSanitizer check: three
sanitized object sets once named their checkout that way.

A checkout below `/tmp` was the exception. The compiler names a macro's
expansion `/tmp/swift-generated-sources/NAME`, and debug information
writes a file relative to the compile's directory when both share a first
component, before any prefix map applies. Linux Swift compiles therefore
name their directory `.`, as Windows ones do. From a checkout below `/tmp`
all 3,494 outputs of the six Linux configurations then equalled those
built in a home directory, under equal keys.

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
staged imports now last until the command's execution ends.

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
[sweep](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50220122092)
of `b9c1227c` passed every job in its first attempt: 1,346 Linux tasks
and 303 macOS tasks rebuilt alike in a checkout at another path than any
job built them in.

## Graphics configuration changes

Add rows for new configurations as their consumers land. Compare the
planned work, resolved keys, materialized archive and header digests,
actual commands and executed tests in a clean and a warm checkout.

| Change | Must reach | Must remain reusable |
| --- | --- | --- |
| One platform's Skia dependency or option | That platform's Skia build, affected links and graphics tests | Every other platform's Skia build and portable preparation |
| Target ABI, SDK or compiler | All artifacts consuming that target input and their affected consumers | Unrelated targets and independent host tools |
| Slang version, included source or shader profile | Affected shaders, consuming package or link and draw test | Skia builds that consume none of those inputs and unrelated shaders |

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

A walk edit reaches the packaged planner, native renderer, [scene benchmark](../graphics/render-benchmarking.md#publication-and-scene-benchmarks)
and frame comparison. A portable metrics edit reaches text layout and the
comparison without rebuilding the walk. An edit to frame execution
reaches the native renderer and its hosts, and leaves the browser and
the packaged planner reusable. A text service edit leaves
both the comparison and Android reusable. A DMA-BUF layout edit reaches
Wayland validation and Linux Vulkan while Android, Metal and the browser
remain reusable.

While [native Metal composition](../graphics/native-render-qualification.md#renderer-lanes)
is under test, a `CompositionMetal` edit reaches `CompositionMetalTests`,
`RendererMetalTests` and `MacPresentationTests` on the Apple GPU. A
`PaintingMetal` edit reaches only the last two. Both leave the production
renderer, `MacHostTests`, general GPU backend, Mac SDK slice, Linux
renderer and Android host reusable, because the Mac host takes its composer
from the tests that select one. On the Mac Studio
the retained-layer test edit reused the frame stores and both Metal
modules, rebuilt the renderer test and reran its lane. Change these
independence cases when product assembly selects the composer.

Repeat the [independence fixtures](#independence-fixtures) for these
cases.

### Windows Skia development evidence

A trial outside the product graph built Skia for Windows on Linux. Its
findings hold for the native recipe that replaced it:

- **Timestamps.** COFF objects carry one. Pass `/Brepro` to clang-cl
  during compilation as well as to LLD at the final link, and check each
  object's timestamp and DLL CRT directives.
- **Swift.** Compile BitmeadowGraphics as a static module: without `-static`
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

Each Windows trial left the Linux, Android and macOS Skia prebuilts
reusable and reran only the lanes its shared sources reached.

### Windows Dispatch product

After [local provisioning](../../collider/internal/fixture/testdata/windows/README.md#provisioning-record),
plan and build `dispatch.windows-x86_64.desktop`. Repeat with a fresh absolute
`COLLIDER_CACHE` and then reuse that cache. Compare each run's key,
state and tree digest. Both local builds produced identical bytes and
the warm build reused the tree. All 184 Dispatch and 20 BlocksRuntime DLL
export names and ordinals matched the SDK's.

The [recipe](../../collider/internal/windispatch/dispatch.go) acquired
Swift 6.4.3 Dispatch on the host. Extraction, patching, CMake and Ninja
ran offline with read-only SDK inputs `a603d303447a`. LLVM 21.1.8 and
CMake 4.3.4 differed from the declared Linux role. Keep these local
results out of hosted qualification.

In the [invalidation test](../../collider/internal/windispatch/dispatch_test.go)
the main queue patch, an SDK header and an import library each change the
key. The stock DLL used as an export reference does not. The
[selection test](../../collider/internal/catalog/keys_test.go)
keeps the task out of hosted builds and wildcard selection. The
[scheduling probes](../graphics/native-render-qualification.md#windows-runtime-experiments)
consume the extracted product.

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
| Pacing removes the retries | At 1,800 starts a minute for the run, [divided among its jobs](ci-architecture.md#registry-scheduling), a [broad rebuild](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49182834645) of 1,211 executions recorded no retry and no blocked task. Preserve that limit. |
| Arrival order starves handoffs | Paced in arrival order, 225 handoffs took a median of 89 s and a 95th percentile of 229 s after publication. Downstream priority brought the median to 56 s and left the tail at 342 s. |
| A reader needs consecutive turns | Each registry operation takes several round trips. `TestVerificationUnderSustainedPublication` holds that a reader is served between writers: permitting one bypass per oldest grant served it in 24 s where seven took 48 s. |
| Job roots are the unresolved tasks | A warm recovery made 495 verified hits to execute seven tasks. Each job's roots are [limited](ci-architecture.md#jobs) to what the complete plan leaves unresolved. |
| Signed results replaced detached proofs | [Signed result transport](#signed-result-transport) cut the registry starts of a broad Linux rebuild from 27,508 to 7,347. |

`TestCatalogKeys/SDKPolicy` holds the reach of the `sdk`
configuration with every output following its key: package optimization
changed 190 keys of the 1,950-task graph, over both native roles, and a
single facade's macOS run path six. Enforce the affected products instead of freezing the graph's size.

### Runtime assembly

Assembly runs in the job that builds the trees it installs. As a job of
its own it shared all 205 prerequisites with the tests job and spent 124 s
of its 124 s fetching the same 93 trees, 132,186,624 bytes, in each of
three rebuilds. No registry schedule removes the cost of reading an
entire build on another runner.

Run [the placement tests](../../collider/internal/cijobs/jobs_test.go)
in both configurations. Check that assembly and every tree it installs
share one job, that a lone assembly miss schedules only assembly, that
no job measures and that a job builds each benchmark program. Compare the hosted runtime
archive digest, transfer bytes and execution time. Report eliminated
waits separately from the delays of surviving pairs.

In the [combined job](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49202431851/job/151363120906)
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
from [the broad run](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49609643680)
used 8,369 requests, including 1,748 blob writes. Repeating with different
keys and warm content used 4,873 requests and zero blob writes. The
[199-task run](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49594369954)
used 1,324 and 756 respectively. Measure real signing, transfer latency,
concurrency and handoff in hosted runs.

Compare the broad run above with [signed results](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49617139814)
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

Run `collider build android.project sdk.package.android` to exercise
the qualification host and the SDK in one graph. The
[catalog checks](../../collider/internal/catalog/independence_test.go)
require an SDK Gradle template edit to rebuild the distribution and its
package without rebuilding the native SDK or the AAR. A shared Kotlin edit
rebuilds both wrappers and the candidate. A qualification Kotlin edit
leaves the release AAR reusable. A CLI entry point edit reaches no task.

For a fresh runner, build `android.project` with a verified Android
Skia prebuilt. Compare the keys and run records after editing
`AndroidRenderEngine.swift`. The host and project must rebuild while
`android.bindings` and `android.generator` stay reusable. A JNI edit must
reach bindings without rebuilding the generator or `android.swift-java`,
the runtime both compile against. Swift Java pin changes reach all three.
Verify that host and framework recipe changes leave the JNI tasks
reusable. Compare the output digest before attributing a downstream
rebuild to a key change. On the declared Linux baseline reproduce the chain with
`collider build android.generator android.swift-java android.bindings android.host android.project --reproduce --await 1m`.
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
`.bitmeadow/swiftpm/android-arm64/out/Intermediates.noindex` after the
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
the tests and measure [cadence](../graphics/render-benchmarking.md#display-work)
separately.

## Hosted job selection

Every hosted task runs in exactly one job. Read a run's traces for a task
and key that two jobs executed, and revisit the assignment if one appears.
The plan derives keys from the declared toolchains, so `collider ci jobs`
on a host that lacks them selects what the hosted plan selects, and a warm
revision selects no product job. Compare runner assignment and the first
executed step with job creation before changing workflow dependencies.
GitHub can give a job a start timestamp even when no runner acquired it.

To judge a change to a system's [jobs](ci-architecture.md#jobs), sample
the [protected push runs](../../.github/workflows/ci.yml) with all job
attempts. Count assigned `xcode-27` runners and annotation-confirmed
acquisition failures. Report other unassigned jobs separately. Group by
revision and attempt before evaluating how often every required job
acquired a runner.

The 18 pushes from [51475632854](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51475632854)
through [51670164605](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51670164605)
on 2026-12-24 UTC, sampled through the latter's first attempt, showed
30 assignments, 10 acquisition failures and six other unassigned jobs on
first attempts. Retries added five assignments, three acquisition failures
and three other unassigned jobs. The last three pushes obtained one,
zero and two of three Mac runners respectively. In the last case both
native jobs ran while the Collider check lacked a runner. This sample
measures allocation pressure. Repeat the comparison on matched workloads
before attributing a change in completion rate to consolidation.

[Run 50276882736](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50276882736)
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

### Role replay baseline

Across the 18 pushes above, nine first attempts obtained every requested
Mac runner. Seven obtained every non-skipped runner across all roles.
Include canceled attempts in those denominators. Do not infer why a job
went unassigned without its check annotation. Deduplicate inherited jobs
on retry by name, runner and original start time. Run 51670164605 added
two Linux assignments and one Mac on retry, consuming another 359 runner
seconds. The first verdict came at 974 seconds and the passing one at
1,715 seconds from creation.

Read each run ID under [verification](https://github.com/bitmeadowhq/bitmeadow/actions/workflows/ci.yml).
Counts below include planning, preparation, checks, reproduction, verdict
and assembly when present. L/M/W count assigned Linux, Mac and Windows
runners. Queue sums creation to start for assigned jobs. Occupied sums
start to finish. Last gives elapsed seconds to the last independent job
on each OS before verdict and join. A dash means the workflow then lacked
that job. These are first attempts on different revisions.

| Workload | Run | L/M/W | Queue s | Occupied min | Last L/M/W s | Verdict s |
|---|---|---|---:|---:|---|---:|
| Warm | 51197296088 | 6/1/1 | 348 | 19.9 | 263/505/360 | 581 |
| Wayland test | 50597708448 | 8/1/0 | 75 | 15.7 | 393/264/– | – |
| Linux compositor | 50639424338 | 10/1/0 | 103 | 30.3 | 598/189/– | – |
| Shared Swift | 51504658524 | 14/3/4 | 149 | 148.0 | 1023/652/1053 | 1122 |
| SDK fixtures and packaging | 51512617969 | 11/3/3 | 198 | 69.7 | 572/335/968 | 1032 |
| Cold Web toolchain | 51487892452 | 14/3/4 | 450 | 183.5 | 1414/974/1082 | 1496 |
| Read-only PR | 51196620222 | 8/1/1 | 68 | 27.5 | 453/214/287 | 485 |

Compare the `hosted-plan` artifact with every retained
`collider-runs-*` result stream. Each selected name appeared in exactly
one product job and each comparable result key matched the plan. A task
can resolve to a hit after an upstream miss. Count repeated reads across
jobs in hits. Setup measures assigned start to the first main check,
production, planning, join or reproduction step when exposed by Actions.
It excludes setup inside composite steps. Wait, execute and upload sum
task seconds including reproduction and can overlap. Pressure gives the
lowest sampled available Linux memory and free checkout disk across
reporting hosts in GiB. Warm jobs kept no product trace.

| Run | Selected / executed / hits | Setup s | Peer wait s | Execute s | Upload s | Memory / disk |
|---|---|---:|---:|---:|---:|---|
| 51197296088 | 0/0/0 | 96 | – | – | – | – |
| 50597708448 | 6/6/36 | 31 | 0 | 120 | 10 | 13.5/77.1 |
| 50639424338 | 174/174/836 | 37 | 0 | 2998 | 795 | 12.7/72.0 |
| 51504658524 | 424/304/1584 | 193 | 1983 | 13405 | 1962 | 9.7/13.8 |
| 51512617969 | 15/15/503 | 179 | 304 | 987 | 27 | 9.5/12.5 |
| 51487892452 | 428/333/1538 | 195 | 3633 | 19931 | 1797 | 8.2/13.2 |
| 51196620222 | 5/5/13 | 109 | 11 | 400 | 0 | 9.9/60.7 |

On the 2,171-task hosted catalog the cold replay assigned 1,769 to
Linux, 290 to macOS and 112 to Windows. The live warm plan retained all
three role checks with zero product tasks. Replay both and each workload
above on the same graph before adopting a placement change. Compare
per-platform release checks, consumer results and reproduction inputs
even on a warm plan. The repository had no branch rule requiring an
individual job name at the baseline. Check again before renaming one.

For each workload use the same acceptance limits on matched trials.
Require identical results and keys, no increase in median occupied runner
minutes, and at most 10% growth in median time to each independent result
and verdict after excluding queue delay. Report acquisition and retries
separately and count qualification for a revision selected for release.
Reserve at least 2 GiB available memory and 5 GiB free disk on both
volumes throughout execution. These are trial budgets. Historical records
lack Mac and Windows memory. On new traces subtract available physical
memory from total for sampled peak use. Linux uses MemAvailable, Windows
uses available physical pages and macOS counts free and speculative
pages. Compare within one OS. A missing sample cannot establish headroom.

### Role trials

The trace gives a command's CPU time only once it ends, and the watchdog
measures its output silence. Neither establishes whether a running compiler
is making progress. Sample its processes for that.

For Linux, `trial=linux-x86_64` replays the whole role on one machine.
Compare it with a full sweep, which divides it. The first such replay,
[run 51699536990](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51699536990),
filled the disk after 1,352 comparisons. Its log records two full Swift
snapshot extractions and six Emscripten installations. Check for one
compiler extraction and at most one Emscripten installation per cold
runner. Inspect `disk.jsonl` beside the trace. Take the maximum allocated
bytes for each owner across complete samples and compare with the
`retained` sample before checkout cleanup. Each root includes its
children. Hard links count at their first owner. Keep samples marked
incomplete separate. The pressure trace also covers untracked files and
determines whether the 5 GiB free-space reserve held.

After sharing the Web tools,
[run 51713881923](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51713881923)
reached the reserve after 1,633 of 1,769 comparisons. The WASI tasks
held 11.33 GiB of work space. Check that all 35 tasks share a single
read-only SDK extraction. A local comparison on matching sources
preserved all 35 output digests with one 348 MiB SDK tree.

[Run 51728696381](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51728696381)
reproduced 1,774 of 1,775 products. The reserve stopped the final
Android CLI emulator task while extracting the system image with
3,840 MiB free. The retained sample attributed 0.12 GiB to WASI
work directories and 27.70 GiB to framework work directories. Those
1,565 tasks had stored 4.18 GiB of outputs. The rest was what the outputs
were made from and each task's own copy of the modules it imported.

A finished task now keeps only its staged imports, and tasks link the
files they staged from one archive. A local replay of 62 release tasks of
the compositor and render server reproduced every output. Its last sample
held 61 of them in 140 MiB of work directories, against 1,575 MiB for the
same tasks in the hosted trial, beside 369 MiB of kept outputs that the
hosted figure includes. Removing the scratch alone left 1,002 MiB for the
62. `.abi.json` files were 67 of the 110 MiB of imports in the largest
task, and no import reads them.

[Run 51763014927](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51763014927)
then reproduced all 1,775 products on one allocation, emulator tasks
included. Free disk never fell below 33.6 GiB in 230 samples, against
3.8 GiB before, and available memory not below 8.5 GiB. The framework
work directories retained 0.74 GiB, beside 8.72 GiB of kept outputs. One
runner therefore holds the Linux role.

[Run 51777836461](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51777836461)
replayed the same 1,775 products on two runners, with processor time
recorded for each action:

| | One runner | Two runners |
|---|---|---|
| Longest job | 117 min | 44 min |
| Occupied runner time | 117 min | 79 min |
| Processor time of all actions | 398 min | 254 min |
| Lowest free disk | 33.6 GiB | 47.1 GiB |
| Lowest available memory | 8.5 GiB | 9.2 GiB |

The machines differed. Over 435 matched actions the single runner used a
median 1.5 times the pair's processor time, from its first ten minutes
to its last, while both allocations ran between three and four actions
at once. Allowing for that, one runner would occupy about 78 minutes: the
same cost as two, and close to twice the time to a verdict. That is one
trial of each, and the allowance is an estimate. The traces of these runs
name no processor. A run's header now does, and `collider report --lanes`
shows it among the conditions that differ. Compare processor time for each
action before wall time across allocations.

Check Linux cache entries by size as well as key. Listing the downloads
directory in the cache manifest let tar include the Swift archive despite
the exclusion. Selecting the files individually in
[run 51724058237](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51724058237)
reduced the remaining downloads from 2,874 to 1,807 MiB. The separate
Swift entry restored 1,118,334,184 bytes.

Use `gh workflow run reproduce.yml --ref main -f trial=windows-x86_64`
or select another role. This compares every stored product of the role
in one allocation without updating inventory. Check the plan for absent
tasks before claiming coverage. Compare the action intervals of the SDK
and release BitmeadowUI compiles. They must never overlap. Record the lowest
memory and disk samples and distinguish reproduction from a publishing run.
The Windows queue charges each of those compiles or a nested SwiftPM build
4096 MiB of memory and 2048 MiB of scratch, other compiles and links
1024 and 512 MiB and other actions 256 and 128 MiB. These are transient
reservations. Check retained output growth separately in the trace.

[Run 51758686332](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51758686332)
replayed the Windows role on one allocation after its libraries left the
driver. It reproduced 111 of 112 tasks. BitmeadowUI's SDK variant compiled
in 231 s and its release variant in 173 s, one after the other, and no
compile stalled. Across 114 samples at least 11,164 MiB of memory and
7,396 MiB of disk stayed free. The SDK consumer failed: SwiftPM names a
download's lock file after the download's whole path, and in
`C:\bitmeadow-reproduction` that made 264 characters, where Windows allows
260. In `C:\bitmeadow-build`, where a build runs, it is 250. The consumer
now keeps that state in a short directory of the account.

[Run 51770926004](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51770926004)
repeated it with that change and reproduced all 112 tasks, the consumer
included in debug and release. BitmeadowUI's SDK variant compiled in 195 s
beside other compiles and its release variant in 123 s, without
overlapping. At least 11,172 MiB of memory and 12,295 MiB of disk stayed
free across 90 samples. One `swift-frontend` held the SDK compile
throughout, with no `swiftc` as its parent, and its processor time advanced
in every sample of the role's Swift processes.

Before that, the driver had stalled in a
[full replay](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51720303334):
it used about 3,521 s of processor time across 352 samples with no compiler
running, no I/O and no growing output, until the silence watchdog stopped
it. Why is not diagnosed. It still links the role's programs, where it has
not stalled. On another stall, sample the driver's own threads before
taking work off it. Revision `f68801f3b` holds the sampler these runs used,
`compiler-progress.ps1`.

[Run 51685206370](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51685206370)
ran the Mac SDK consumer in both configurations and the sandbox denial
test on one Xcode allocation. The isolated Go suite and Linux suite
both lacked a Windows-only dependency in their offline checks. After
prefetching the pinned module graph,
[run 51686652545](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51686652545)
passed all three role checks. The Mac requested one runner even with
no product misses. The two observations cover separate parts of the
schedule. Neither supplies a cold combined comparison.

The Mac consumer trace recorded 82,720 KiB free plus speculative at
its minimum across seven samples, with 39,655,980 KiB of disk free.
Even its first sample recorded only 123,232 KiB available on the
7 GiB VM. This fails the 2 GiB trial reserve before the check starts.
Keep checks and products sequential. The Mac's headroom under a cold build
is unmeasured, since the samples leave out the memory macOS could reclaim.
Measure that and swap if a Mac job is killed or stalls for memory, or
before running its checks beside its products.

On the same revision the Windows SDK job recorded six samples
with at least 12,519,080 KiB available and 15,597,392 KiB free disk.
It ran both consumer configurations but neither BitmeadowUI compile.

### Hosted check selection

[CI architecture](ci-architecture.md#selecting-colliders-tests) says what
Windows and the Mac run of Collider's tests. To check the selection, compare
the `tests` of a run's `hosted-plan` artifact with what its jobs ran and
with the record its verdict signed. `collider ci jobs` prints the same
selection for a checkout, against the store's records.

Two measurements on 2026-12-27 chose its form:

- **One machine or none.** Replaying the import graph over the 69 pushes to
  `main` before, 21 left the packages that differ by system unchanged. A key
  for each package and one key for each system spare the same machines. Keys
  for each package also leave out part of the work of the other pushes: 37%
  of the packages' seconds remained on Windows and 41% on the Mac.
- **Linux runs everything.** The 47 packages that judge nothing of the
  system took 40 s on four cores with the race detector and a warm Go build
  cache, and another 49 s to build without one. A push needs that machine
  anyway, and most pushes change something its tests read.

In 400 completed runs, 18 had failing Go tests. A test that failed on
Windows or the Mac while Linux passed was in a package the selection
covers, but for one failure of `internal/catalog` on Windows. The weekly
sweep covers that package there.

The [maintainer fork](https://github.com/bitmeadowhq/bitmeadow/pull/2)
used standard hosted runners with attempt-local products, before any check
was selected. The following times
are seconds from creation to completion, the sum of job durations and
the planning job's duration. Durations include setup. All role and hygiene
checks ran.

| Successful control | Projected checks and product work | Elapsed | Job sum | Plan |
| --- | --- | ---: | ---: | ---: |
| [Initial fork](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49179388862) on `fdd0640f` | All checks without a verified baseline, six product jobs | 821 | 2,536 | 39 |
| [Protected policy change](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49182045639) | All eleven checks against `4feb2a22`, no products | 200 | 360 | 48 |
| [Fork after the base changed](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49182460443) | Linguist comment only against `d73e12d5`, eleven reusable checks, no products | 103 | 265 | 33 |
| [Fork Swift leaf](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49182812479) | Both catalog suites, Swift and docs against `d73e12d5`, Linux tests and AddressSanitizer | 804 | 593 | 26 |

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

### Selection controls

On 2026-12-14 UTC, `actions/permissions/fork-pr-contributor-approval`
reported `all_external_contributors` for this repository. The only
fork pull request, [#2](https://github.com/bitmeadowhq/bitmeadow/pull/2),
reported `MEMBER`. Recheck author association and an actual approval
before counting an external trial. The organization and repository
runner lists were empty. The sole organization runner group was
`Default`, with public repositories excluded. The hosted runner
management endpoint reported that this organization does not support
that facility. This inventory establishes the absence of a larger
runner group. Test restrictions before adding one.

| Trial | Required outcome |
| --- | --- |
| Unchanged inputs, or a Swift edit, removal or rename | Windows and the Mac start for no test of Collider, and the evidence names the record each gate stood on. Linux and hygiene run whole. |
| Go source, test or test data | Each system runs the packages built from it that differ by system, and no other. A file built for one system alone runs nothing on the other. |
| Role pin, toolchain declaration, Go version or module, launcher, selection rule or verification workflow | Both systems run every package they answer for. |
| Failed or cancelled push followed by an unrelated edit, or a changed pull request base | What did not pass is still outstanding, since only a pass is recorded and its key names its inputs. A pull request's own result stands for nothing. |
| A test that reads a file no key covers | It fails on Windows and the Mac, where the checkout lacks the file. |

The [selection's tests](../../collider/internal/selftest/selftest_test.go)
hold the second and third rows on a fixture. Repeat the others on a hosted
run after changing the rules, the last by adding such a read on a branch.
Repeat the pull request on an approved
fork in [contributor CI Phase 1](contributor-ci-plan.md#phase-1-check-every-pull-request-on-hosted-runners).

### Missing machines

A run GitHub has [no machine](ci-architecture.md#missing-machines) for in
part is read from its artifacts, since nobody can stage one:

| Event | Read from the run |
| --- | --- |
| No Mac for any macOS job | Every Linux and Windows job ends as it would have. `verdict` passes. It lists the macOS jobs under `unstarted` and none of them under `unsuccessful`, with the macOS package untested and the others qualified. |
| A Mac for the product job and none for its reproduction | The macOS package is untested, and names each input without a record of its reproduction. |
| A macOS job fails and another has no machine | The macOS package has failed. |
| The failed jobs are rerun with a Mac | The macOS package qualifies at the same revision, and the other platforms' records stand. |

The tests in `collider/internal/cijobs` hold each verdict. A test there also
holds that in the real catalog no platform's package waits for a machine
other than its own and the Linux role's.

The [sweep](../../.github/workflows/reproduce.yml) fetches each platform's
package on the role that hosts it, records the planned key, manifest and
output digest, and executes nothing.

### Reproduction records

A reproduction record follows one product. After a protected reproduction
job passes, `collider ci jobs` at the same revision names nothing to
reproduce on that role.
Changing an input of a released task names that task and its consumers
again, and a product published by a run that stopped before reproducing it
is named by the next plan.

A [qualification](ci-architecture.md#qualification) compares products a
push already published. The [planner test](../../collider/internal/plan/resolve_test.go)
holds the rules of a comparison against a store that publishes a product
only after the reproduction has executed its task: equal bytes are recorded
as reproduced, other bytes fail that task and keep both copies while its
consumers repeat against the published product, a product no job
publishes within the wait fails the task and blocks its consumers, and
without a wait a missing product is refused before anything executes.

Only the qualification workflow signs a record or a qualification. The
[identity test](../../collider/internal/product/identity_test.go) signs each
kind of record as each workflow of protected main and holds which of them a
reader accepts, those a push signed before included.

[Run 50016215382](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50016215382)
signed the first protected reproductions: `reproduce-macos-arm64` repeated
85 products alike and recorded each. The plan at that revision then named
none of them.

## Revision isolation

Five cancelled jobs began Android host key `8fd6c07f35e4` without
recording completion. Of 76 completed products in the
[Linux tests job](https://github.com/bitmeadowhq/bitmeadow/actions/runs/48923034179),
67 appeared as verified hits in [its successor](https://github.com/bitmeadowhq/bitmeadow/actions/runs/48923646024).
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
[Run 49480942781](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49480942781)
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
the declared keys, and runs the device lanes
under its own. `collider setup` lists each fact as declared and as the host
has it: a package declared by its upstream version matches every Debian
revision of that version.

The hosted `xcode-27` image rolls a new Xcode out over days, and a job
lands on the old image or the new one until it has. Image `20261216.0451`
installs Xcode 27.3 build `27C47` and image `20261123.0387` stops at 27.2
build `27B52`. In [run 50012917907](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50012917907)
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
those. [Run 50226981673](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50226981673)
built all 303 on image `20261216.0451.1`, and a second runner of that image
rebuilt them to the same bytes. A developer's Mac with the same Xcode
matched 191 of them then, and matches all of them under the
[confinement](#macos-confinement).

### Fresh Linux host

A host that holds the role's declared packages and nothing else of the
role derives the hosted keys, fetches the hosted products and rebuilds
them to the stored bytes. Check it where only the base system is
installed, after a change to the role's host packages, the launcher or
setup.

1. Start Ubuntu 26.04 from its base image. A container serves when it runs
   privileged: bubblewrap cannot create its namespaces in an unprivileged
   one. Mount the checkout as a copy-on-write layer and keep `.bitmeadow` and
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
   compares each output with the stored one.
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

[Run 50200751203](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50200751203)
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
3. Build the isolated test lanes on a host
   whose own start files name no level. The framework links and the Skia
   build read the marks they require. In an application built with each
   linker, find the SDK's own
   [processor check](../distribution/swift-sdk-distribution.md#linux-sdk).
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
| A Swift library | `libBitmeadowGeometry.so` holds 550 VEX-encoded instructions where the baseline build held none. |
| A linked program | `x86-64-baseline`, `x86-64-v2` and `x86-64-v3`: the start files' levels and the link's. |
| A linked library | `x86-64-v3`, the link's. Without the link's mark it carried none. |
| Skia | 3,054 of the 3,056 members of its 22 archives carry the mark. The other two are ICU's data table, which holds no code. |
| The SDK's application | The stock toolchain linked `SDKConsumer` on the workstation with GNU ld 2.47. It needs `x86-64-v3`, which only Skia's objects name there. |
| The refusal | A program the linker marked `x86-64-v4` ended with `CPU ISA level is lower than required` and status 127. A program that loads a library marked so ended the same way and named the library. No processor below x86-64-v3 was at hand. |
| LLD | A program LLD 21 linked carried no level, not even the start files'. |
| Keys | Of the 1,343 Linux tasks, 201 resolved to another key and 1,142 wait on a producer that did. 300 of the 302 macOS tasks changed with them, because the same change edited files of the framework and Skia recipes, which their keys cover. The two Vulkan generation tasks kept theirs. |
| Products | The hosted run below published 1,004 Linux products of other bytes and 332 of the same bytes under new keys. On macOS 296 products kept their bytes under new keys, and the consumer check's record alone differs, for the package it names. |
| The workstation's lanes | 67 isolated native test lanes, the consumer check and `android.project` passed, and `collider environment verify` matched the sixteen trees in 1 m 4 s. The GPU, session, Wayland fixture and Wasm lanes did not run there. |
| The hosted run | [Run 50257754500](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50257754500) at `172c0ac1` passed on both roles: the builds and tests, the three sanitizers, Android, the headless GPU, loader, Wayland fixture and Wasm lanes the workstation left out, both reproductions and both platform packages. It published SDK `0.33.0`, and an external application resolved it on each role. |
| Lanes that need hardware | `test.gpu-drm` and `test.session-kms` have not run at the level: no hosted runner has their hardware, and the workstation's display was in use. |
| Render benchmarks | Unmeasured on the workstation, where another track was measuring. The hosted records below decide nothing. |

Three inputs surfaced.

| Input | Evidence | Result |
| --- | --- | --- |
| The Swift driver's `-target-cpu` | `unknown target CPU 'x86-64-v3'` from the Clang importer, which takes the name as a processor to tune for. | Swift follows the importer's `-march`, which the compile passes with `-Xcc`. |
| libstdc++'s `std` module with SSE3 | `cyclic dependency in module 'std': std -> _Builtin_intrinsics -> std` in the two Swift modules that import C++ and were built first: `<random>` includes `<pmmintrin.h>`, and Clang's `mm_malloc.h` includes `<stdlib.h>`, which libstdc++ wraps. | The Swift compile names `mm_malloc.h`'s guard, so Swift imports neither `_mm_malloc` nor `_mm_free`. Remove it when a toolchain's `std` module builds with the level alone. |
| Skia's raster pipeline | 1,242 `-Wpsabi` warnings for its 512-bit vectors without `-Wno-psabi`. | The flag stays: the vectors pass between static inline helpers and no call crosses that ABI. |

The hosted `benchmark.core` and `benchmark.linux` lanes ran at the level in
[run 50257754500](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50257754500)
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

5. Resolve a revision protected main has built from a first clone and an
   empty cache. Every task must be a hit and none may execute. Then append
   a private declaration to one framework source and build again: the
   tasks that execute must be the ones whose keys moved. Restore the
   source and rebuild stored tasks against the store, which compares every
   output with the stored product:

   ```sh
   COLLIDER_CACHE=/absolute/empty/cache collider build --results fetch.json TASK...
   COLLIDER_CACHE=/absolute/empty/cache collider build --reproduce TASK...
   ```

6. When a new tool enters the build, or a denial has no explanation,
   record what the build touches with Endpoint Security. As root, from a
   terminal that holds Full Disk Access, start each logger in a process
   group of its own, since `eslogger` records nothing of its own group:

   ```sh
   eslogger exec fork exit > processes.json
   eslogger open create rename unlink link clone copyfile truncate \
     xpc_connect bootstrap_look_up uipc_connect uipc_bind iokit_open > events.json
   sh -c 'exec collider build --reproduce --results results.json "$@"' MARKER TASK...
   ```

   Wait until both recordings hold an event made after the build ended:
   the logger encodes about 12,000 events a second and queues the rest
   without loss. Keep the processes that descend from the one whose
   arguments hold the marker, and name each one's action by the
   `.bitmeadow/work/<task>` directory in its arguments or working directory.
   Add `stat access readlink readdir getattrlist chdir` for one task of a
   recipe to see the paths a tool asks about without opening them. Give
   each path an owner and delete the recordings, which hold every
   process's arguments and environment. Endpoint Security reports a
   question only about a path that exists and shows no TCP connection, so
   the profile denies what a recording cannot show.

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
[run 50417750774](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50417750774)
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
| The single path against the profile's first builds on the Mac Studio, which ran beside the path it replaced | Every key changed, because every recipe did. All 647 outputs are the same bytes. |
| The consumer check on the runner while it selects another Xcode | Refused before it builds, naming the selection and the command that selects the role's Xcode. |
| `collider setup` on the runner | Every fact of the role matches. A runner of this image reports System Integrity Protection disabled in [run 50413582783](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50413582783) and the authenticated root enabled, which is why the role asks for the second alone. |

| Measure | Mac Studio | Hosted runner |
| --- | --- | --- |
| Cold selection | 2 m 31 s | 23 m 3 s, and 23 m 58 s on the changed host, at a load average above 40 |
| Warm selection, each task cached after a lookup that misses | 7 s | 7 s |

The cutover's first build on protected main changed every macOS key once.
Against the products main held before it, 110 of the 647 outputs changed,
for the three causes below, and the other 537 are the same bytes under new
keys.
[Run 50424084972](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50424084972)
at `5db27415` was that build. Both roles rebuilt everything in 37 m 3 s,
both reproduction jobs passed, the macOS package published and its
consumer passed, the Linux package qualified as the bytes already public,
and the run promoted SDK `0.34.0`. The Mac Studio then planned the 603
macOS tasks of that revision as 600 hits under the run's keys. The other
three are the Apple GPU lanes, which no hosted job runs.

The 110 outputs the cutover changed have three causes, each a consequence
of the fixed environment.

| Cause | Outputs |
| --- | --- |
| `SDKROOT` is set. An image the Swift driver links then records the SDK's version, 27.3, in its build version, where it recorded the deployment target, 27.0. The image's UUID and signature follow, and its symbol bundle carries the UUID. | The 103 trees the Swift driver links, of 114. The nine libraries Clang links recorded 27.3 before. |
| A release image names the trees it loads by digest in its run paths. | The release images among those trees, whose dependencies changed. |
| A macro expansion nested in another records its buffer's path. The buffer lies in the action's own temporary directory, which the checkout's prefix map writes as `./.bitmeadow/work/TASK/tmp`. | Two objects, of `RuntimeGraphTests` and `GPUMetalTests`. |

On 2026-12-18 each host cloned `3dac5cff`, whose products protected main
had published, and resolved the selection with an empty cache: the Mac
Studio beside its working checkouts, and a clean hosted runner in
[run 50428732627](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50428732627).

| Step | Mac Studio | Hosted runner |
| --- | --- | --- |
| Clone with the three submodules a build reads | 8 s | 15 s |
| The selection from an empty cache | 302 hits in 4 s, and again in 3 s | 302 hits in 6 s, and again in 7 s |
| The cold build that resolution replaces | 2 m 31 s | 23 m 3 s |
| A private declaration appended to `BitmeadowLogger.swift` | 19 keys moved and those 19 tasks executed, in 55 s. The other 283 stayed hits. | The same 19, in 2 m 20 s |
| Three stored tasks and what they consume, rebuilt and compared | 8 tasks, each the stored bytes, in 6 s | 8 tasks, each the stored bytes, in 9 s |

No task executed in either resolution, the consumer check and the lanes
included, and neither downloaded a product: a hit verifies the stored
product's proof, and its bytes arrive when a task that executes consumes
them. The edit fetched what its 19 tasks consume, and the cache then held
431 MB of products on the Mac Studio. The 19 are the framework's two
compiles, the SDK compiles and test objects of what imports it, and
the documentation. Sixteen wrote the bytes they had, which ended the edit
there: no library, link or lane ran. The edited build's 302 keys and 647
output digests are the same on both hosts.

Contributor verification, the reproduction sweep and the hardware lanes
ran at the same revision.

| Check | Result |
| --- | --- |
| Contributor verification of a comment added to `BitmeadowLogger.swift`, as [pull request 5](https://github.com/bitmeadowhq/bitmeadow/pull/5) | [Run 50431427562](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50431427562) passed every job. The macOS job fetched main's products and built what the change reached in 4 m 18 s, and the Linux job in 4 m 2 s, where each role's full build takes 19 minutes. |
| The same pull request's first run | [Run 50428848906](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50428848906) failed Collider's check on the Mac alone: `TestAFailureInsideAMacRootNamesWhatTheKernelDenied` read the log before the kernel had reported the denial. Sixty repetitions on the Mac Studio reproduced it. A read that finds nothing now repeats over three seconds, and 120 repetitions pass. The fix moved no key: [run 50431309175](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50431309175) on protected main built nothing and passed in 13 m 34 s. |
| The reproduction sweep of protected main | [Run 50428732033](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50428732033) passed every job in 24 m 12 s. A runner rebuilt the macOS role's stored products in another directory to the stored bytes in 20 m 41 s, a fresh runner of each role fetched the release candidates and executed nothing, and the sweep recorded its inventory. |
| Protected verification | [Run 50424084972](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50424084972) above, with the three sanitizer jobs and both reproduction jobs. |
| The Apple GPU lanes on the Mac Studio | `GPUMetalTests`, `RendererMetalTests` and `GPUViewportTests` passed on the test programs the hosted run built, which the Mac fetched. |
| A native application and the external SDK | The published macOS package's consumer built and ran its clients in the same run, and it promoted `0.34.0`. The samples built against that version on both roles in [run 50427818386](https://github.com/bitmeadowhq/bitmeadow-sdk/actions/runs/50427818386). |

The profile costs a start and nothing a build can show. A recipe's command
starts behind `sandbox-exec` once, and everything it starts inherits the
profile at no further cost.

| Measure | Mac Studio | Hosted runners |
| --- | --- | --- |
| Cold selection before the confinement | 2 m 33 s | 21 m 55 s and 27 m 41 s |
| Cold selection under the profile | 2 m 31 s | 14 m 50 s to 25 m 3 s across three runners, each at a load average near 40 |
| A program's start on the host | 2.0 to 2.4 ms | 3.5 to 6.4 ms |
| A program's start in an action, 300 times in three trials | 8.3 to 9.3 ms | 15.4 to 26.7 ms |

Hosted runners differ from each other by more than the profile changes
either: the same confined selection took 25 minutes on one and 15 on the
next.

These findings explain the confinement's rules. Endpoint Security recorded
the selection on both hosts on 2026-12-17, before any action was confined,
and the probes ran on the Mac Studio.

| Finding | Rule |
| --- | --- |
| Before the confinement a hosted runner and the Mac Studio wrote the same bytes for 191 of 307 tasks. The 116 that compile objects differed in debug information alone, in 2,999 strings that name two host paths: Xcode's directory and the per-user temporary directory, where the compiler keeps the buffer of a macro expansion nested in another. No host path reached a key. | Prefix maps write Xcode's directory as one path on every host, and an action's temporary directory is its own. |
| Collider started `xcrun` 1,160 times and `xcodebuild` 298 times to resolve a host's toolchain, and an action's tools came through the launchers of `/usr/bin` 1,796 times. Each reads the host's Xcode selection, keeps a lookup cache in the per-user temporary directory whatever `TMPDIR` names, and adds `SDKROOT`, `CPATH=/usr/local/include` and `LIBRARY_PATH=/usr/local/lib` to the tool it starts. Inside a profile a launcher reports the Xcode license unaccepted, because `xcodebuild` is refused the preferences that record it. | Collider finds the declared Xcode itself and every action runs its programs by path. Collider writes the Skia XCFramework without `xcodebuild`. |
| Xcode's `git`, started through a link, reads the configuration of the `/Applications/Xcode.app` its build names, which is another Xcode on a hosted runner. | Xcode's program directories lead an action's `PATH`, and no action links to a tool. |
| A rule that names `/tmp` matches nothing: rules match resolved paths. | The profile names the directory each path resolves to. |
| A profile that denies by default aborts every program unless it may read the root directory itself. The Swift driver loads a framework that Xcode keeps beside its developer directory. | The profile shows the root directory's own entry and the whole application that holds Xcode. |
| A sandbox applied inside a profile is refused. The compiler's plugin sandbox then fails and it reports the macro's implementation missing. | A compile passes `-disable-sandbox` and SwiftPM `--disable-sandbox`. |
| An allow rule marked for reporting names each allowed operation, but 2,000 compiles reported 369,388 operations in four seconds, after which the log stored no report from any process until the Mac restarted. | No profile reports an allowance. The log carries denials alone. |
| The system removes every `DYLD_` variable from the environment of a program it protects, which `sandbox-exec` is. | A lane's library paths are set again inside the profile. |
| Foundation's temporary directory is the per-user one on the host under `TMPDIR`, `HOME` and `CFFIXED_USER_HOME` alike. Inside a profile that hides the per-user directories it follows `TMPDIR`, and `docc` stages 49,218 files there. Foundation's home follows `CFFIXED_USER_HOME` and not `HOME`. | The fixed environment sets `TMPDIR`, `HOME` and `CFFIXED_USER_HOME` inside the action's directory. |
| A compile without a module cache path chooses the per-user cache directory. | Every compile names a module cache. |
| `git`, which SwiftPM starts in a package inside the checkout, finds the checkout's repository and refreshes its index. `git`, `codesign` and gn's Python read the time zone. | `GIT_CEILING_DIRECTORIES` names the action's directory and `TZ` is UTC. |
| `/bin/sh`, which ninja starts for each of Skia's 1,767 commands, starts the shell `/var/select/sh` names. | The profile shows that link and the role requires it to name `/bin/bash`. |
| Three recipes passed the caller's whole environment. On a hosted runner their compilers received 117 variables, and the build step holds the job's tokens. | Nothing passes from the caller. |
| No action needs a Mach service to compile, link, package or write the documentation. Every program asks for the log, notifications and the directory service as the system library starts. | A build action's profile names no service. |
| SwiftPM's build service starts its tools with `PATH` and its own variables alone, so its compiler asks `xcrun` for the host's selection whatever `DEVELOPER_DIR` a recipe passes. Its GPU client opens the GPU and the window server. | The consumer check stays on the host and requires it to select the declared Xcode. |
| No module of the repository holds a `.metal` source. The Metal compiler belongs to a toolchain mounted under `/var/run/com.apple.security.cryptexd/mnt/` in a directory whose name ends in a random suffix. | No profile shows the Metal Toolchain. |
| Hosted runners report System Integrity Protection disabled and the authenticated root enabled. | The role asks for the authenticated root alone. |

Of the hosted selection's 17 lanes, 16 run under the profile. Fourteen
reach nothing beyond their own files. `RendererTests` and `UITests` keep
image fixtures in the temporary directory, and `UITests` passes without
the font service it asks for. `SkiaGraphiteTests` opens a Metal device and
the window server and runs on the host, as do `GPUMetalTests`,
`CompositionMetalTests`, `RendererMetalTests`, `MacPresentationTests` and
`GPUViewportTests`, which need an Apple GPU family
and run on a developer's Mac alone.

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
Follow the sweep's [fetch job](../../.github/workflows/reproduce.yml) and request
`collider build --fetch-only --expect-keys KEYS --output sdk.package.linux:release=FILE sdk.package.linux`
with the map and destination substituted. Compare the downloaded file's
SHA-256 with the verified release output and across roles. Resolving
metadata alone leaves the payload untested.

Require zero executed tasks and record the role, planned and resolved
keys, verified manifest digest, transfer and output digest. The sweep's
`fetch` job does this for every release the plan does not hold, on each
role that hosts one of its targets: `fetches` in `collider ci jobs` names
them, so a platform's package is fetched on its own role whatever holds
another's. Exercise a missing expected product, mismatched key, invalid proof
and damaged download in fixtures. Each must fail without a local rebuild.
Keep these checks distinct from fresh compilation and published consumer
tests.

The [sweep](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50220122092)
of `b9c1227c` fetched every
release on fresh runners and executed nothing: `sdk.package.linux` on the
Linux role, `sdk.package.macos` on the Mac, and `sdk.release` on both.
Both roles derive one key for `sdk.release` and receive one manifest and
one file.

### Product store inventory

Use the [product store retention rules](collider-architecture.md#product-store).
Each protected attempt records its [inventories](ci-architecture.md#release-qualification)
in the store: the revision and every hosted task with
its key, verified manifest digest, layers and what it reads, hits included,
with each gap named. The opened inventory protects work in flight, the
closed one adds the attempt's qualifications and unsuccessful jobs, and a
successful sweep adds the swept one. The records outlive Actions logs.

Read one attempt with `collider ci inventory RUN ATTEMPT`. It prints each
stage and how the attempt stands:

| State | Recorded | Meaning |
| --- | --- | --- |
| complete | closed, no gap | Every hosted task had a product and every job succeeded. |
| partial | closed, with gaps | A task had no product, or a job was unsuccessful or had no machine. The inventory names each. |
| running | opened only, jobs outstanding | The attempt may still publish under the keys its plan lists. |
| interrupted | opened only, every job ended | The attempt was cancelled or lost before it closed. Its plan lists the keys it may have published under. |
| swept | swept only | A sweep rebuilt alike every product it names. |
| unrecorded | nothing | The store has no inventory of the attempt, which is never the same as an empty one. |

`added` is what the closed inventory names that the opened one did not, so
an attempt that reused everything adds nothing. `--since RUN/ATTEMPT`
measures what the newest stage names that another attempt's did not. Each
manifest and layer counts once by digest.

Each state has been read from a protected attempt: `running` while jobs
ran, `partial` with a failing test named, `interrupted`
after a cancelling push, `unrecorded` from before the records existed, and
`complete`. [Run 50207416117](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50207416117)
at `58b7d558` closed `complete` with a product for each of the 1,652
hosted tasks: 1,652 manifests, 2,297 layers and 5,956,203,914 bytes,
counted once by digest. That is what one revision holds. The
[Linux environment](collider-architecture.md#linux-environment) changed
every key of both roles and added 1,015 layers of 2,887,518,497 bytes,
because a layer whose bytes do not change is stored once under both keys.
The [sweep](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50220122092)
of `b9c1227c` recorded the first swept inventory, and the
[sweep](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50428732033)
of `3dac5cff` the next, which is the latest passing sweep the retention
rules root.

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
[run 50036436783](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50036436783)
shows `test.UITests.linux-x86_64` under key `9e8a8f70e54b…` failing in
attempt 1 as job 154247775577 and executing to a pass in attempt 2 as job
154271854977, both named `linux-x86_64-tests`, each with its own log
address. Reading the branch over a window that held only the
[sweep](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50051889826)
found `test.CompositorWaylandRuntimeTests.linux-x86_64` failing in both
sweep attempts under key `ebeac2d7d9c1…` with no pass among the failed
job's records. The store named attempt 1 of run 50036436783 as that key's
builder, and its record holds the executed pass: 12 records of 4 attempts
in 22 requests.

A failure and a pass under one key say that no input separates them, so
read the failing lane's own log for what did. `test.UITests` failed that
way on both roles, each time in a retained-observation test whose wait
reported a missing update. Three failures were read: both attempts of the
[sweep](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50212339491) of
`e8556bd0` and [run 50204475890](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50204475890)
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
the next line. The [sweep](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50220122092)
of `b9c1227c` held the actor for 7.7 s on Linux and 19.4 s on macOS and
passed the lane on both.

## Open

- **External inputs and other hosts.** The pinned libwayland fixture's
  cursor library carries its installation prefix for icon lookup. The
  framework comparison holds that prebuilt input fixed. Qualify its
  relocation separately. The [Android comparison](#android-chain)
  covers the pinned arm64 package.
- **[Contributor CI](contributor-ci-plan.md#omit-work-only-on-signed-evidence).** An approved external
  fork has yet to exercise the [selection controls](#selection-controls).
- **[Reproduction beside the build](#reproduction-records).**
  [Run 50405614477](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50405614477)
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
  [version publication](#version-publication): a shared gate that fails, a
  candidate that fails and a publisher that stops before or after its push.
  Fixtures hold each rule. Read
  each row from the first protected run in which it occurs.
- **A version that follows another with one release each.** 0.0.1 had none
  before it. Read from the next delivery that the macOS candidate runs the
  executables linked with it, that the comparison lists the commits since it,
  and that its number follows. Then read a push during a delivery and a run
  started again.
- **A version promoted without its public rebuild.**
  [Run 50424084972](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50424084972)
  promoted `0.34.0`, the first version since `sdk-consumer` was removed.
  Both candidates passed, `publish-sdk` committed the version 6 m 10 s
  after `sdk-bundle` started and `sdk-publication` ended 2 m 59 s later:
  9 m 9 s in all, against the 11 m 10 s of
  [run 50257754500](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50257754500),
  4 m 3 s of them after its promotion. Its logs show the first row of
  [version publication](#version-publication). The macOS candidate resolved
  the SDK at `0.33.0`, linked `GPUConsumer` and `FoundationConsumer` with
  it, and ran both unchanged beside the candidate's frameworks before its
  test passed. `publish-sdk` pushed `0.34.0` alone. `sdk-publication`
  resolved the package at `0.34.0` in `TestPublishedSDK` and only then ran
  the command that records. Three failure rows stay
  open, and only a run shows them: executables that fail beside
  the candidate, a version that does not resolve, and a job that stops
  between the promotion and the publication.
- **An Xcode update under the confinement.** Deferred until Xcode 27.4 is
  released and the hosted `xcode-27` image holds it on every runner. Then
  follow the [update procedure](collider-architecture.md#xcode-and-system-updates):
  move the role to it, read that every task that reads Xcode changes key
  while Linux, Android and portable keys remain, and return to 27.3 to
  the keys and products it had.
- **A file job's charge after its job ends.** The
  [sweep](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50051889826)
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
  [sweep](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50212339491)
  of `e8556bd0` and the [sweep](https://github.com/bitmeadowhq/bitmeadow/actions/runs/50220122092)
  of `b9c1227c`. The [run of `752d4c74`](#hosted-job-selection) then
  failed the `unchanged` case under AddressSanitizer with the keymap
  already installed, and passed it alone from the same programs: the
  charge outlived a job that had completed, with no revocation. The
  deinitializer would explain that, the cause stays unconfirmed, and the
  failure is not particular to the `revoke` case.
