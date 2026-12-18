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

Linux run `20261215T172445.058Z-4243442122` installed 11 public
interfaces in the session prefix and 21 in the shell prefix. Neither
archive included a package or private interface. Linux SDK run
`20261215T172342.605Z-358160088` and Xcode 27.3 run
`20261215T172453.121Z-3387371240` passed their descriptor and consumer
checks. The macOS slice linked 39 framework units. The local publisher
test checks hidden package entries, a damaged download, idempotent
publication and retention of the previous documentation site.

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
Xcode 27.3 passed the 0.18.0 to 0.19.0 executable swap after narrowing
the baseline build. Compiling the entire current UI client against
0.18.0 had required the newer `BackdropView` before the swap could run.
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

With the packages declared on the tree after `31e194d2`, the plan derived
1,649 keys. The README edit changed `sdk.slice.linux`, `sdk.slice.macos`
and `sdk.documentation-sources`, left the two release checks, the two
consumers and `sdk.docs` below them without a key and kept the other 1,641,
both surfaces among them. Editing
`platforms/linux/window-client/Sources/NucleusWindowClientWayland/EvdevKey.swift`
changed the window client in its four configurations and `sdk.slice.linux`,
left 93 Linux keys below them underived and kept every macOS, Android, Wasm
and documentation key. Linux run `20261217T083759.362Z-2436369634` then
built `sdk.package.linux` over that edit: 4 of its 88 tasks executed, the
window client's release framework, the slice, the release check and the
package, and `sdk.surface.linux-x86_64` kept its key. A new public member of
`NucleusGeometry.Point` changed ten keys, left 633 underived across all four
targets and kept 1,006, the Skia bundles among them. The exported Linux
package's manifest compiled only under `os(Linux)` and failed elsewhere
with "This Nucleus SDK supports Linux".

[Run 50016215382](https://github.com/nucleus-os/nucleus/actions/runs/50016215382)
at `731e17b6` qualified the macOS package with the Linux target suspended.
Its plan selected 357 tasks and left 1,295 out. The four gates passed, the
Mac built its 42 misses and `reproduce-macos-arm64` repeated all 85 inputs
alike. `qualify` recorded `sdk.package.macos` as
`sha256:bcc7414f4df983b60917278a47db5aa9a142fdc18a1cbb8625ea37366605e1a6`
with those 85 inputs, 223 other checks and the package output
`sha256:4cb953d2def0b5229b3b09d9e5994deedb8cd3776313f4e5147c93ccdbaccbe4`.
`sdk.package.linux` and `sdk.release` were held with the suspension's
reason. `collider ci qualified` from a workstation printed the macOS
record at that revision and found none for the other two. With the entry
removed, [run 50021760252](https://github.com/nucleus-os/nucleus/actions/runs/50021760252)
at `43f5d55a` selected all 1,652 tasks and scheduled the four outstanding
misses. It qualified the macOS package again for the new revision, from
the same 85 recorded inputs under that attempt's own gates, while the
failed Linux tests left `sdk.package.linux` and `sdk.release` unqualified.
With those tests passing,
[run 50030209639](https://github.com/nucleus-os/nucleus/actions/runs/50030209639)
at `ace10d72` named all 88 Linux inputs due and repeated 87 alike. The
stored `skia.prebuilt.linux-x86_64` [did not follow its key](#linux-compiler-reproduction),
so `qualify` named that one missing reproduction for `sdk.package.linux`
and for `sdk.release` and nothing else.
[Run 50036436783](https://github.com/nucleus-os/nucleus/actions/runs/50036436783)
at `f9013694` rebuilt Skia with the declared compiler. A
[wait that a held main actor expired](#lane-comparison) failed `UITests`
in its first attempt. The
second reproduced the 16 Linux inputs that had no record, the Skia prebuilt
first among them, and `package-linux` recorded `sdk.package.linux` as
`sha256:cfe6879e8c599ed406d02d1d26151c613156e3faf81049c2cd7c957b65fd106f`
for package `sha256:78488a45bd9ecc40112a6500d2955283cf4538c693b46ee5954cf1e81f467300`.

[Run 50052374976](https://github.com/nucleus-os/nucleus/actions/runs/50052374976)
at `1b3f264b` qualified the Linux package with the macOS role suspended.
The plan selected 1,349 of 1,652 tasks and held `sdk.package.macos` and
`sdk.release`. The Linux role rebuilt the 92 tasks a documented session
channel changed and repeated the 4 inputs that were due, and
`package-linux` recorded
`sha256:d1a13d385571435057dff22e4dd3ecd3663cbbcd0e3752785e1651fea37f7dff`:
three gates, 88 reproduced inputs and 1,214 other checks. No macOS job ran,
and `qualify` named the suspension for the two releases it held.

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
at `2788ac0e` published the first platform package while the run failed on
two Linux tests. The Linux role's reproduction named nothing due and its
package, publisher and consumer were skipped. The macOS role repeated its
7 due tasks, and `package-macos` recorded qualification
`sha256:bcd394222112cbee720c007f1275a6884e5a4ee49b16e9876ee2e9be2d25984d`
for package `sha256:87f267b0a2db91d7864cd56b3460325fa70b191fa8f6323646c7d160f025d200`.
The publisher verified 39 assets through their public URLs and pushed
`platform/macos-arm64/87f267b0…` at SDK commit
`25b663365d04074008e2a28d9c6ba4a988d52452`, a child of the SDK's `main`
at `0.28.0`, which stayed where it was and started no sample run.
`consumer-macos` pinned that commit, built and ran, and recorded
publication `sha256:848d0fb6c4294bb5ca616aafeb21b8b83b5fa665295188869b9fb237d0c11eb1`
and consumption `sha256:11c44ff39fd346655ef657f3b29979775d6bc11eb4eeb2a22119779ac1441a68`.
`collider ci publication sdk.package.macos` at that revision printed all
three with nothing missing. On the Linux workstation the same pin failed
with `This Nucleus SDK supports macOS`, and a fresh client declaring
`from: "0.1.0"` still resolved `0.28.0`.

[Run 50030209639](https://github.com/nucleus-os/nucleus/actions/runs/50030209639)
at `ace10d72` then assembled the same macOS package. `package-macos`
recorded qualification
`sha256:79c67cffeb09055ac65a451d4f2cbd30a510fca4c8cd84d51108f175f3cff73d`
for that revision, found the package public and consumed, and
`publish-macos` and `consumer-macos` were skipped. The tag, its commit and
both records stayed as they were. The Linux chain stopped at its
reproduction, so no Linux tag appeared.

[Run 50036436783](https://github.com/nucleus-os/nucleus/actions/runs/50036436783)
at `f9013694` published the first Linux package. `publish-linux` pushed
`platform/linux-x86_64/78488a45…` at SDK commit
`c8eb3e08b89ddbbc041c7ee743ef83b9d896faf2`, and `consumer-linux` pinned it,
built and ran, recording publication
`sha256:69e0d2e6e7f8caf258c6d3177edb3ff29fb6c7edb25e2927a74249945b502793`
and consumption
`sha256:2590d1558d392707d792bcdcde6c58f3841ac5211ff7b0d78ff12c0cd0301aee`.
The macOS chain qualified the same package bytes a third time, as
`sha256:1fdfb67fc6b74c3b88749be4079448b119967921616a88f6d4396ecdf7d1cc5d`,
after Skia was rebuilt under a new key and the package's recipe changed,
and again started no publisher. The first attempt showed the failed-job row
from the other side: with `linux-x86_64-tests` failed, the macOS chain
finished and the Linux chain published nothing.

[Run 50052374976](https://github.com/nucleus-os/nucleus/actions/runs/50052374976)
at `1b3f264b` published an updated Linux package with the macOS role
suspended. `publish-linux` pushed `platform/linux-x86_64/e9f94907…` at SDK
commit `9bfce0f38f1f49a4ccc36955df770861966676d9`, a child of the SDK's
`main` at `0.29.0`, which stayed where it was and started no sample run.
`consumer-linux` recorded publication
`sha256:1b8a167e4d1cbaeeb188a03751596718470baf1606e99931afa42d2b5c7fb7b9`
and consumption
`sha256:ecd87694301c3c38bbf30a671270d6e9ed7635d8d1f31001cabc89e422401d07`.
`package-macos`, `publish-macos` and `consumer-macos` were skipped, and
`collider ci publication` at that revision reported `sdk.package.macos` and
`sdk.release` unqualified. Both Linux tags and the macOS tag stand beside
the versions.

[Run 50226981673](https://github.com/nucleus-os/nucleus/actions/runs/50226981673)
at `f3a3c75c` built and reproduced every macOS task under
[Xcode 27.3](#hosts-that-differ-from-their-role), and `publish-macos`
failed after verifying 37 assets. It created the release that holds
`Tracy.xcframework.zip` and read the asset's public address one second
later, which answered 404. The release and the asset were complete. The
publisher now waits for a missing asset as the table states.
[Run 50235528070](https://github.com/nucleus-os/nucleus/actions/runs/50235528070)
at `b981107a` published `platform/macos-arm64/8ca837fb…` at SDK commit
`70bd5bc49cd63bd63fa3bdbc15077b41786fa534` and `0.32.0` at
`e8a7dea01867dfe8ca5a3d6e31d55aae8be5e282`. The consumers of both passed.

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
at `f9013694` promoted the first version from published packages, in its
second attempt. `qualify` recorded `sdk.release` as
`sha256:9ad865dc5526ae772cbc9751a94d60f5486b14529c873b1946f24a371c9c949c`
for release `sha256:0ff5b30f845ede08806b646e5a08011cd53f52b442b94a3bddadc6b220975723`.
`sdk-bundle` read both packages qualified, public and consumed at the
revision, and the release itself lacking only its publication and its two
consumers. `sdk-candidate` passed on both roles and `publish-sdk` pushed
`0.29.0` at SDK commit `037399e191ae3e2127a8b34f489ce27ed56ad150`, whose
tag names the revision and the release digest. `sdk-publication` recorded
publication `sha256:3c5b30bd0dc9d76bceb5453f1a459362e0358d566f715551b6c725b40634cf79`
and promotion `sha256:cd690ab9f043cca5bb6a6975e54570ccf77fb381231039347b0fbf7cc56c9698`,
which names `platform/linux-x86_64/78488a45…` and
`platform/macos-arm64/87f267b0…` with their commits and publications.
`sdk-consumer` recorded both roles, and the SDK repository's
[sample run](https://github.com/nucleus-os/nucleus-sdk/actions/runs/50049913093)
for `0.29.0` passed. `collider ci publication sdk.release` at the revision
then printed nothing missing, and `collider ci versions` listed 29
versions: `0.29.0` with its promotion and the 28 before it without one.

[Run 50052374976](https://github.com/nucleus-os/nucleus/actions/runs/50052374976)
at `1b3f264b` held that version through a macOS role suspension while the
Linux package advanced. The plan held `sdk.release`, so `sdk-bundle`,
`sdk-candidate`, `publish-sdk`, `sdk-publication` and `sdk-consumer` were
skipped. `collider ci versions` still listed 29 versions, and the SDK's
`main` stayed at `0.29.0` beside the new Linux tag. On the Linux
workstation a fresh client declaring `from: "0.1.0"` resolved `0.29.0`,
the new Linux pin and the one before it each resolved, built and ran, and
the macOS pin failed naming its platform.

[Run 50056053102](https://github.com/nucleus-os/nucleus/actions/runs/50056053102)
at `480da913` removed the suspension. The plan selected all 1,652 tasks
and named one outstanding miss, `sdk.release`. Both package jobs qualified
their packages at the revision and found them public and consumed, so no
platform publisher ran. `qualify` recorded `sdk.release` as
`sha256:696fc309e9a37f10226a8795289cff554c9bda8649e8c24c6b51ebbd46f4d3c6`
for release `sha256:8acf188baf76f213a888975bdfdd1436d56c32cf532722015953c8437df2d7af`:
four gates, 177 reproduced inputs and 1,426 other checks. `sdk-candidate`
passed on both roles and `publish-sdk` pushed `0.30.0` at SDK commit
`83b652ce3e30bb3f152daa7593b051abcaf201bb`. `sdk-publication` recorded
publication `sha256:c71ba1c0b63355f6492af0f68b0caf790e690d00de0cc528835f38f8a85c444b`
and promotion `sha256:70a8041697f7878aa2f2597427e53c4ac6cf29b5a003182734d251e1d698b189`,
which joins `platform/linux-x86_64/e9f94907…`, the package the suspended
run published, with `platform/macos-arm64/87f267b0…`. `sdk-consumer`
recorded both roles. `collider ci versions` listed 30 versions, the last
two each with its promotion.

The run's second attempt repeated every job at that revision. `sdk-bundle`
read the release public and consumed with nothing missing, so the
candidates, the publisher, the publication record and both consumers were
skipped, as were both platform publishers and their consumers.
`collider ci versions` printed the same 30 versions and promotions,
`collider ci publication sdk.release` printed the same record, the SDK's
`main` stayed at `0.30.0` beside the same three platform tags, and the
attempt's inventory opened and closed alike with nothing added.

Both versions and every platform pin stayed usable afterwards. On the Linux
workstation `0.29.0` and `0.30.0` each resolved, built and ran, as did both
Linux pins. On a Mac `0.29.0` passed with its binary baseline and the macOS
pin resolved, built and ran. The qualifications of the two versions name
177 inputs each: the 88 of the Linux package, the 85 of the macOS package,
and the Skia framework, the documentation sources, the documentation site
and the release itself. 172 are the same key and product in both versions.
The five that differ are the four Linux tasks the documented session
channel changed and the release. The SDK repository's
[sample run](https://github.com/nucleus-os/nucleus-sdk/actions/runs/50059312040)
for `0.30.0` passed on Linux, and its Mac job passed when rerun after
GitHub provisioned no runner for the first attempt.

Through `0.33.0` a job named `sdk-consumer` built each public version a
second time on both roles and recorded each result. The chain now ends at
`sdk-publication`, and the macOS check of the preceding version's
executables moved into the candidate. On 2026-12-18, before that change was
pushed, the release `0.33.0` exposes,
`sha256:651d29606913d38328e732588aae2483384be42c80232d66af28c2d868f627b6`,
was fetched by key on both machines and passed `TestCandidateSDK` on the
Linux workstation and on the Mac Studio with Xcode 27.3. The Mac linked
both executables with `0.33.0` and ran them beside the candidate's
frameworks. Those frameworks are that version's own, so the run shows the
procedure and no binary change. `TestPublishedSDK` resolved `0.33.0` at
`03ddcf1d7462fb64c1ec25ddcf8a1b662f2fc9bc` on the workstation in 7 seconds
and downloaded the Skia and Slang bundles. `collider ci publication sdk.release`
at `172c0ac1` and at `752d4c74` read the release complete on its
publication, with each package consumed on its own role.

[Run 50331752118](https://github.com/nucleus-os/nucleus/actions/runs/50331752118)
at `e74a4d5b` carried the change and rebuilt nothing. Both package jobs
qualified their packages at the revision and found them public and
consumed, so no platform publisher or consumer ran. `qualify` qualified
`sdk.release`, and `sdk-bundle` read it published as `0.33.0` with nothing
missing and no consumption of its own. The candidates, the publisher and
`sdk-publication` were skipped, and the SDK repository's newest version
stayed `0.33.0`. The run took 17 minutes 16 seconds, 10 of them waiting
for a macOS runner for the Collider check. A version promoted through the
changed jobs stays [open](#open).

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

Frameworks Phase 7 and Swift SDK distribution Phases 6 and 7 closed
with [hosted verification at f9a10dc8](https://github.com/nucleus-os/nucleus/actions/runs/49632022339/attempts/2).
The publisher retry kept 0.8.0 and ran both consumer jobs against that
tag. [Ubuntu 26.04](https://github.com/nucleus-os/nucleus/actions/runs/49632022339/job/152863217443)
passed in 10m23s. [Xcode 27.2](https://github.com/nucleus-os/nucleus/actions/runs/49632022339/job/152863217964)
passed in 6m15s using the product build's declared toolchain.

#### Independent sample verification

The [standalone Ubuntu build](https://github.com/nucleus-os/samples/actions/runs/49637244665)
exposed a missing `xf86drm.h` that the complete Linux role already supplied.
Install `libdrm-dev`, `libgbm-dev` and `pkgconf` with the SDK development packages.
The [pinned builds](https://github.com/nucleus-os/samples/actions/runs/49637762346)
and [0.8.0 selection](https://github.com/nucleus-os/samples/actions/runs/49637789642)
passed on both hosts after that correction.

[Release discovery](https://github.com/nucleus-os/samples/actions/runs/49640831267)
selected the new tag and skipped the previously dispatched version.
The [0.9.0 sample run](https://github.com/nucleus-os/samples/actions/runs/49640850420)
built four Linux packages and five macOS packages. Persistence passed
on both platforms and the GPU example passed 36 tests on macOS.

The hourly schedule never fired in the workflow's first nine hours, and
versions 0.10.0 through 0.16.0 were tagged untested. The SDK repository
now starts the run itself. Its [first Samples run](https://github.com/nucleus-os/nucleus-sdk/actions/runs/49723319859),
dispatched there for 0.16.0, called the samples workflow without a
credential and passed on Ubuntu and Xcode. A dispatched
[reconciliation](https://github.com/nucleus-os/samples/actions/runs/49724747981)
then requested one run each for 0.10.0 through 0.15.0 and none for
0.16.0, which the SDK repository had already run. All six passed on
both hosts. Version 0.17.0 was the first whose publication carried the
workflow: the publisher pushed the tag, and the tag started
[its own run](https://github.com/nucleus-os/nucleus-sdk/actions/runs/49728982099),
which passed on both hosts.

The [focused Ubuntu consumer](https://github.com/nucleus-os/nucleus/actions/runs/49637844834/job/152886467499)
passed in 3m28s. On the Mac Studio with Xcode 27.3, the GPU and Foundation
clients linked against 0.8.0 ran unchanged beside the 0.9.0 frameworks.
Both tags carried identical manifests and framework checksums. This
verified the replacement procedure across tags. Repeat with changed
binaries to establish compatibility after an implementation change.
The [first hosted Xcode consumer attempt](https://github.com/nucleus-os/nucleus/actions/runs/49637844834/job/152886467441)
was cancelled before any steps ran. Hosted confirmation of that check
remained open at closeout.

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

No output follows the time an entry is given. With extraction choosing
the times, the full Linux selection executed 1,300 tasks whose 2,607
output digests equal those of the build before it, apart from the three
benchmark measurements, and all 107 lanes passed. The Mac compile
outputs were [equally unchanged](#mac-link-relocation).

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

The Linux half of the release relocates as a whole. A clone at another
path, with a cache holding only acquired sources, executed all 83 tasks
`sdk.release` reads on Linux, from the Skia build to the release check.
Their keys and all 284 output digests equal the main checkout's.

The rest of the Linux selection relocates but for one flag. The same
clone executed 1,254 tasks to equal keys. Their 2,504 outputs equal the
main checkout's apart from the benchmark measurements and the objects
of TracyBridge, TextBackendNative and SkiaGraphiteBridge under
UndefinedBehaviorSanitizer, which named the checkout through their
include paths and changed the keys of the 31 trees and lanes that read
them. Their compiles now name those paths
[relative to the checkout](#work-removed-in-phases-14).

A task executes in a directory named for it alone, and no mount stands
between a Linux compiler and the checkout. With that change the full
Linux selection executed 1,271 tasks. Of the 2,521 outputs the build
before it also wrote, all are equal but those three object sets, the 27
trees that link them and the three benchmark measurements. The SDK
slice kept its bytes, and all 107 lanes passed. On the Mac, where the
directory's number used to reach each object that read a staged import,
85 object sets and the 48 trees that link them changed once, and the
slice with them.

On the frozen Wayland server selection, two Linux builds at one checkout
path used separate account caches and fresh compiler module caches. Each
reused the same Skia and pinned libwayland products and executed 339
tasks. All 341 keys and 711 output digests agreed, including all 146
framework object sets (79 release and 67 address), eight program object
sets and 112 editor location archives. The warm repeat executed no tasks.
The checkout retained extracted dependency trees between runs. This
comparison establishes reproduction across cache roots at that checkout.
The smaller compiler fixture covers checkout relocation and a resolution
held open.

To repeat the selection, pass these lane names to `collider build`:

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

Before the link ran in its task's directory, with Xcode 27.3 and its
linker, the libraries of thirty shipping tasks built at two paths agreed
in all 58 compile outputs and differed in all 15 link trees. Without a
policy the map carried each object's absolute path and modification
time. `-reproducible` alone left the path, so the UUID followed the
directory. A Swift program's map named its module by absolute path, and
each symbol bundle the absolute path of its image.

With the current recipe, one checkout and a copy of it two directories
deeper under another root resolved all 285 Mac tasks outside the lanes
to equal keys and 631 equal output digests. The copy built every one in
a cache of its own. That covers the Skia products, every release and
shipping library and program, the symbol bundles, the SDK slice, its
surface, its documentation site and the release check. The symbol
bundles kept their content: the NucleusUI shipping bundle holds 2
compile units and 21,293 subprograms before and after, the UI test
program 65 and 44,182, and `dwarfdump --verify` reports no errors.
Against the build before the change, every compile output, the Skia
products, the surface, the documentation site and each lane's record
were unchanged. The 113 link trees, the SDK slice that holds them and
the record of the consumer that reads the slice changed once.

With each task in a directory of its own, the same pair of checkouts
agreed again on all 285 keys and 631 output digests, the copy having
executed 284 tasks in an empty cache, and the 20 Mac lanes passed. The
compiler fixture no longer excepts a Mac from its second resolution
beside an open plan.

A task's directory outlives the task. In the first trial each task
removed its directory as it ended, and two Mac test programs failed to
build `Testing` from its interface: the compiler's shared module cache
named a module map that an earlier compile had read in another task's
directory, and it was gone when the later compile opened it. The
directories now last until the command's execution ends.

Hosted CI repeats the comparison on every protected push: each role's
[reproduction job](ci-architecture.md#jobs) rebuilds what the run built of
the releases from a second checkout in another directory of a fresh
runner. At `7831bee6`, which built the whole release, the Mac job reproduced
all 88 of its tasks and their 210 output digests under the declared
Xcode 27.2, from the Skia build through the slice, the documentation
site and `sdk.release` itself, and the Linux job all 83 and their 284.
Each job's `results.json` artifact lists the tasks as `reproduced`.

The [sweep](ci-architecture.md#jobs) repeats every stored product that
follows its key, the lanes' records included, in the jobs the build
divides into. Dispatch it with
`gh workflow run reproduce.yml --ref main` once the revision's
verification has published. Read each job's summary: a task that
diverged names the archive entries that differ, and the job's
`collider-runs` artifact holds both copies under `differences/`. The
[first sweep](https://github.com/nucleus-os/nucleus/actions/runs/49728645052),
at `4af68a37`, repeated 1,633 tasks in nine jobs on fresh runners.
1,630 reproduced their 3,244 output digests, among them all 304 Mac
tasks, the Android chain and 611 release tasks and lanes. Three
diverged, each judged alone while its consumers reproduced from the
stored product: the three UndefinedBehaviorSanitizer object sets the
relocated build had found, in the objects that include Tracy or Skia
headers.

The [second sweep](https://github.com/nucleus-os/nucleus/actions/runs/49734982289),
at `d25704bb`, followed the change that gave each task a directory of
its own. It repeated 1,334 tasks, and 1,333 reproduced their 2,607 output
digests, the three sanitizer object sets among them. The Mac products of
that revision were not yet stored, so its Mac job repeated only the five
whose keys the change had left alone.

One task diverged: `android.bindings`, in `libSwiftJava.so`. The two
copies differ only in debug information and the build identifier that
follows it. Three debug strings name the directories the compile imported
modules from:
`./.nucleus/work/0/android.bindings/modules/SwiftJava.swiftmodule` in the
stored copy and `./.nucleus/work/android.bindings/modules/SwiftJava.swiftmodule`
in the rebuilt one. The stored product predated the change. The change
moved the directory, which reached the library's bytes, and edited no file
of that task's recipe, so the task kept its key and the store kept
serving the old bytes. The framework products escaped only because the
same change edited their recipe.

The directory names are now part of every key: `internal/layout` holds
them, and every recipe's identity includes it. With it, a build of two
lanes and the Android bindings executed 58 tasks under 58 new keys and
wrote 126 of 127 output digests as before. The one that changed is the
bindings tree, whose digest equals the one the sweep's fresh runner
rebuilt in another directory.

The [third sweep](https://github.com/nucleus-os/nucleus/actions/runs/49749389512),
at `1bcf0921`, passed. The run before it had rebuilt every product under
the new keys and published no SDK version, because the release's bytes
had not changed with its keys. Fresh runners of both roles then repeated
all 1,633 stored tasks in another directory and reproduced their 3,253
output digests: 304 Mac tasks with 650 outputs, the five tasks of the
Android chain, 611 release tasks and lanes, and the address, thread and
undefined-behavior configurations.

## Work removed in Phases 1–4

The first isolated trials exposed work that answered no question the build
asked. Each is gone, with the change that removed it.

- **Host comparison for every task.** Each task compared the host's
  installed packages and toolchains with its declarations by asking the
  package database again, which was nearly all of a fully reused run. A
  resolution reads each installed package once.
- **Recipe and source reads for every task.** Each key listed its recipe's
  Go sources and asked Git for its sources separately. A resolution reads
  each recipe once, and a plan reads the checkout's state once.
- **Combined compile and link.** A test product compiled its sources and
  linked in one action, so any change to a framework it loads recompiled
  the product. Programs compile into objects in one task and link in
  another.
- **Source locations inside the binary module.** A framework's module
  output carried its `.swiftsourceinfo`, which changes with every edit, so
  a private edit changed the module's digest and recompiled every client
  for bytes no client's object depends on. Phase 4 separated that output.
  Phase 5 removed it from the shared product.
- **The wrapped module object.** On Linux the compiler wraps a module in
  an object beside it, which the module output stored and nothing linked.
  The compile removes it.
- **A work directory with a random name.** Each resolution worked in a
  directory the compiler wrote into objects and debug information, so no
  two clean builds wrote the same bytes and every consumer took a new key.
  Numbered directories fixed a checkout that resolved alone, and a mount
  hid the number from a Linux compiler, which a Mac has no means to do.
  A task now executes in a directory named for it alone, and what a
  resolution keeps lives apart, where no tool is given a path.
- **Waiting for a cache entry nobody stops using.** Tasks that found the
  toolchain's module cache missing each waited to install it alone; once
  one had, the rest waited until no compile held it. A waiting user shares
  the entry as soon as its holder does.
- **Lanes sharing machine-wide names.** Two lanes that run the compositor
  runtime suite at once each start an X server, and one took the display
  lock under `/tmp` that the other had just released and was checking for.
  A sandboxed test run has a `/tmp` of its own.
- **Directories of interrupted resolutions.** An interrupted resolution
  left its work directory in `.nucleus`. The next command the checkout
  admits empties the task directories, and the next resolution to claim
  a slot for what it keeps empties that.
- **A header's path in a sanitizer's report.** Clang applies no prefix map
  to the location of an UndefinedBehaviorSanitizer check or to the name
  of an unnamed type, so a C++ object that read a header through an
  absolute include path named its checkout. A relocated build of the
  Linux selection differed in three objects for that reason, and in the
  31 trees and lanes that consume them. A C compile names the
  checkout's include directories relative to it.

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
used separate Ninja directories for Dawn with D3D12 and for that same
configuration plus Skia Vulkan. Both consumed the same pinned source
closure. The combined build also used Vulkan Memory Allocator. Both
included Tint's HLSL writer. Neither enabled Dawn Vulkan.

Check the outer GN action as well as nested compilation. Ninja's
`-d explain` showed a spurious rebuild when the Dawn helper wrote
`Windows Kits` unescaped in its depfile. Escape spaces after path
normalization. Finish the action before checking consumers because its
generated headers are side effects of producing the archive. Restaging
the Dawn revision refreshed the version header and rebuilt the 15 Skia
Dawn units. Both unchanged builds then reported no Ninja work.

The opt-in experiment used Collider acquisition, identity and sandboxed
builds outside the product graph. Key the local Ninja directory on the
host role, target and GN arguments, source pins, patch digests, Visual
Studio manifest, sandbox layout, compiler environment and host tools.
The D3D12-only Skia key began `b4b99ac58168` and adding Skia Vulkan
yielded `fca098f3535b`. Repeat both builds and require no Ninja work.

Separate output paths reached Dawn through generated source filenames.
Mount the dependency inputs at `/windows` and each private build at
`/out`. After this change the two archives still differed in 502 bytes.
The first differences were COFF object timestamps. Pass `/Brepro` to
clang-cl during compilation as well as LLD at final link. Check each
object's timestamp and DLL CRT directives. The two independent builds
then produced identical generated include trees (nine files) and the
same 55,242,284-byte Dawn archive with SHA-256
`a735ece3ce19bf82a9bacb6ad138c16a84f721998eeb323113ab25d4a1e5a06d`.

The subsequent local product trial gave Dawn its own Collider cache
entry (`efdddee41292`). Build with the pinned GN action on a miss.
Retain the archive and generated include tree together. Verify their
paths and contents on each lease. The consumer GN overlay removes the
nested build dependency and uses the read-only product. Both Skia
configurations acquired the same entry and built without private
Dawn trees. Compilation and linking consumed that same product.
In an isolated cache, modifying either the archive or a header forced
replacement while an intact entry was reused.

The experiment fixes the producer's Skia GN defaults and assumes
unchanged staged sources and host libraries. Validate the full recipe
closure, independent worktrees and hosts before publishing a shared
product.

The corresponding Skia plan entries remained reusable on Linux
(`8858db7a16d5`), Android (`b63a51359187`) and macOS (`307e1ec1c178`).
Windows product keys, SDK header export and cross-host reuse still
require the configuration trials above.

The [Windows panel trial](../graphics/native-render-qualification.md#windows-swift-transfer-panel)
compiled NucleusGraphics as a Swift 6 static module in the offline
application step. Without `-static`, the consumer imported local Swift
symbols as DLL entries. Linking with the static module removed those
warnings. Keep the Swift sources downstream of both graphics archives.
The Windows CRT import for color transfer changed the Linux release key
from `b44201b98fad` to `2014a5c03259` and the Wasm module key from
`e302d39d3585` to `0733fac220a8`. Both rebuilt successfully. The Windows
experiment still compiles the module directly in the fixture and has no
production Windows task.

The offline application step compiles the renderer's `PaintRasterizer.swift`
with the Swift 6 launch unit and `InternalImportsByDefault`. It imports
the existing bridge module map and links the bridge's `Drawing.cpp`.
Use the Swift toolchain's Clang and bridging headers together for the
application units, with `/MD`, `/EHsc` and function-level linking. The
separate 15-file Dawn backend control still disables exceptions.

The text trial added DEPS-pinned ICU and HarfBuzz to the offline Skia
consumer. D3D12 alone (`8191be0e2dff`) and the combined configuration
(`396ec75e555a`) reused Dawn `efdddee41292`. The x64 DLL CRT audit
counted 15 SkParagraph members, 77 in SkShaper, two in SkUnicode core
and 451 in SkUnicode ICU. GN already includes the 72 HarfBuzz members
in SkShaper and the 447 ICU members in SkUnicode ICU. Link each once.

Linking Swift Foundation exposed duplicate `uprv_getDefaultCodepage`
definitions. The two ICU archives also shared `uprv_detectWindowsTimeZone`
and `uprv_getWindowsTimeZoneInfo`. Prefix these private Skia ICU names
in the Windows consumer flags. Check the symbol tables again when
either pin changes. Package Skia's own `icudtl.dat` beside the image.

The fixture builds the full NucleusUI and TextBackend Swift
modules for desktop Windows, with the source-built Core and concurrency
libraries and the SDK's static Foundation and CRT. The launcher checks
registry lifetime through the C++ fixture. Importing the native layout
service to inspect an optional text position in that consumer triggered
a Swift 6.4.3 deserialization failure for the MSVC optional operator.
Recheck that importer case on a toolchain change. The games partition
and the asynchronous scheduling probes remain separate.

SDK header discovery reads both drawing and device translation units
and their private header. The catalog edit tests change the drawing
source and header independently. Each reaches the Linux renderer tests,
Android host and both SDK Skia artifacts. The Linux SDK bundle rebuilt
at `4563da82a70b`. The Android host build and import checks passed at
`68326852c203` and the Linux renderer tests passed at `b6820d0e8e4b`.
The next plan found all three results in cache. The three platform
prebuilt keys above stayed reusable.

Adding the DirectWrite font manager changed the Linux SDK bundle to
`8e4db20dcb0a`. The Windows CRT math imports changed the Wasm geometry
module from `407bae0025ed` to `f1ed7b312167`. The native comparison
passed at `5086209eaf61`. Linux ran 791 UI tests (`f9ebf773a1da`) and
90 renderer tests (`f329f987909d`) successfully. The Android host build
and import checks passed at `e6152c6b8037`. The next plan reused all
five results and the prebuilt keys above remained unchanged.

The [retained panel trial](../graphics/native-render-qualification.md#windows-swift-transfer-panel)
added RenderModel, RenderHost and AppHostBundle to
the Windows application step. The render model uses CRT math on Windows.
Both Skia configurations reused the existing Dawn product and reported
no Ninja work. The Android host rebuilt at `01f4ba84c73e`. Linux ran
the render model (`129dc5fe202d`), render host (`c840c381e714`), runtime
graph (`f38a8ad47302`), renderer (`538ffe599daf`) and UI (`6b62b990b572`)
tests. All 968 passed. The next plan reused the five test results, the
Android host and both Linux and Android Skia prebuilts.

Live publication added NucleusWindowing and NucleusPresentation to the
Windows Swift build. The launcher compiles the presentation planner with
the rasterizer. The planner uses TimeConversion directly for resource summary
timing so it can build independently of FrameDriver. The paint reveal fix
rebuilt the Linux renderer at `e2ca9237b394` and all 91 renderer tests
passed at `dbe852f84e44`. The Android host rebuilt at `59e7e5be000b`.
The next plan reused both results and the same Skia prebuilts.

The [cached panel](../graphics/native-render-qualification.md#windows-swift-transfer-panel)
uses the bridge's offscreen surfaces, image snapshots and recorder
ownership from Drawing.cpp. The launcher compiles the texture producer,
registry and compositor with the paint dependency values independently
of the image decoder. Both Windows builds reused Dawn and reported no
Ninja work. Linux rebuilt the Graphite bridge at `df62b829d593`.
All 91 renderer tests (`d6044063ff90`) and 793 UI tests (`fc249fffcf83`)
passed. Android rebuilt the host at `d02a350daa18`. The next plan
reused both test results, the Android host and both Skia prebuilts.

The image and damage trial shared the frame driver's texture resolution,
damage calculation and accumulator repair with the Windows launcher.
The Linux Graphite bridge rebuilt at `693fa2b6b7e3` and the renderer at
`c9c1b198014b`. All 92 renderer tests (`e236edb35db2`) and 187 Linux
compositor renderer tests (`6d72d4beec20`) passed. Android rebuilt the
host at `7a5c53d9bac6`. The next plan reused both test results, the
Android host and both Skia prebuilts. Both Windows configurations reused
Dawn and reported no Ninja work.

The raw decode trial added the Windows worker, blocking synchronization
and the renderer's image manager to both launch consumers. Both reused
Dawn and Skia. Relinking reproduced the two executable digests. Linux
resolved the blocking library at `8b922a8c68d3`, the Graphite bridge at
`6a049e41e822` and the renderer at `a8da914b107a`. All 92 renderer tests
(`c40d44dfdad6`) and 187 compositor renderer tests (`3d2870eb93ec`)
passed. Android rebuilt the host at `380519c8ef6a`. The next plan reused
both test results, the Android host and Linux Skia `8858db7a16d5`.

Sharing the output ledger's revision completion check rebuilt the Linux
renderer at `76d6495b41c9`. All 92 renderer tests (`e1ecbb71b0d1`) and
187 compositor renderer tests (`8718e17b831e`) passed. The Android host
rebuilt at `cbba344adfa0`. A second plan reused both results and the
host. Linux and Android Skia remained at `8858db7a16d5` and `b63a51359187`.

The [Xwayland comparison](../graphics/native-render-qualification.md#windows-presentation-through-nucleus-xwayland)
reused runtime `809db68023cf` and linked the changed session tests at
`abb2c407987c`. The local fixture adds the executable digest and a
fresh exchange path to the KMS lane inputs. The two package runs
executed at `887fbd985f96` and `0b6d276314f4`. The ordinary filtered
lane at `eb728b50cb62` passed the xterm control and skipped Proton.
Both Windows configurations reused Dawn and Skia. Changing the display
server required no relink.

The final cross-platform check rebuilt the macOS Skia framework
(`fbb104649e83`), Graphite bridge (`c87b0ee65082`) and renderer
(`8c9eae8aa899`) under Xcode 27.3. The existing Skia prebuilt
(`47a5b62ca8b9`) stayed reusable. All 971 render host, render model,
runtime graph, renderer and UI tests passed. This check covered compilation
and the CPU test lanes. It did not exercise Metal hardware.

Linux rebuilt the SDK Skia bundle (`3a618b9d0062`). The UI and runtime
graph lanes passed 799 tests. A separate run passed 36 tests covering
paint and frame damage, the output ledger, frame driver and render host.
The Wasm paint and Foundation comparisons executed and passed. The six
other Wasm comparisons and the Android host (`cbba344adfa0`) reused
matching results.

The Windows fixture imports one restored Valve Proton Experimental
build into a separate Collider cache. The runner tree digest
(`82584c7e51e2`) entered the KMS execution arguments alongside the
executable digest and fresh exchange path. The two sessions executed
at `facdb5f20009` and `edc24a618d8a` with the same cached Linux runtime
and unchanged Windows executables. The fresh path also changes the key,
so these runs do not isolate invalidation by the runner alone.
Offline integrity tests rejected changed payloads, executable bits,
symlink targets and extra files. Host Linux libraries remain external.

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
records the first two Linux and Mac cold and warm pairs after pruning
dependencies. It also isolates the Mac linker correction. With ready
action priorities, two Linux cold runs in the development checkout
repeated all 232 keys and 565 output digests. Both warm builds executed
zero tasks. The change of checkout path relative to the original
measurement changed only 71 location archives. The cold critical path
was 158.9 s (157.7–160.1), summed execution 599.4 s, compile actions
573.8 s and warm critical path 1.5 s (1.4–1.5). These runs are below
the Phase 1 cold range.

A paired control and priority run in the same checkout, each with new
result storage and the same two seeded fixtures, matched all 232 keys
and 565 output digests. Critical path was 159.2s then 158.0s, summed
execution 604.7s then 603.7s, compilation 579.2s then 576.0s and slot
wait 15.7s then 20.5s. The warm runs executed nothing and took 1.5s
then 1.6s. This pair establishes output equivalence. It cannot resolve
a throughput improvement or a reduction in slot wait.

After the final recipe changes the development checkout executed 230
tasks and reused two seeded fixtures. All 565 outputs matched the previous
run in that checkout. The critical path took 153.7s cold and 0.6s on
the 232-hit repeat. Compilation totalled 565.5s. Treat this as a single
observation since the earlier trials also reused three remote results.

For the frozen server, check out `d162a623` and repeat the ten
[Linux lanes](#linux-compiler-reproduction) at the same path. Apply
only the ready-action admission and downstream-depth changes from
`6752498e` to that checkout. Each fresh store supplied one cached
product, three verified remote hits and 337 executions. All 341 keys
and 711 digests matched. The two critical paths took 171.8s and 168.1s,
summed slot waits 72.4s and 56.9s and summed compilation 728.0s and
703.7s. Neither warm run executed a task (1.5s and 1.8s). This pair
isolates the code change from the server cutover. The different
compilation costs still limit attribution.

The [Mac selection](../architecture/system-architecture-qualification.md#matched-cache-trials)
first isolated the timestamp on the generated resource accessor.
Fresh compiler and product caches at one checkout produced 65 equal
keys and 170 equal output digests, including the shader editor locations.
The two cold critical paths were 59.4s and 59.6s. Warm repeats ran no
actions and took 1.2s and 1.3s. Keep source relocation separate.

The Linux compiler fixture reproduced a different `locations` digest
in the second checkout in release and AddressSanitizer builds. Swift's
file prefix map left the difference intact. Omitting module source info
made every shared output agree. Run the [navigation test](../../collider/internal/bsp/navigation_test.go)
with `collider --go-tool test -race ./internal/bsp -run TestCheckoutNavigation -count=3`
from `collider/`. It compiles a provider elsewhere, keeps the original
source accessible, synchronizes the client's SourceKit-LSP index and
asks for the definition of a call through Collider BSP. All three
trials on each host returned the consumer checkout's provider file.

At `9dd10890`, repeat the two selections above with independent compiler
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

On the current server, run
`collider test WaylandServerTests.linux-x86_64 --filter alternatingSnapshotsMatchEveryByteOfAFullImage`
and repeat with `--debug`. Both row strides passed. Swift Testing
reported 15 ms for both cases together in release. This uses the current
48 by 96 fixture. Keep the old full-image workload separate.

For the [full-image workload](../graphics/render-benchmarking.md#full-image-shm-reference),
fetch the attested `benchmark.wayland.linux-x86_64` results at keys
`b42042694a4d`, `4c46226f5fae` and `122e72738609` from the broad runs below.
The executable trees had the same SHA-256 digest
`1c8bc517c64b581d2bbcbf7a941f9cfa1cb43ef5dd5a736e68ff6c18c07566f1`.
Execution of the entire Wayland lane took 585.3s, 595.4s and 661.8s. For each
of socket and storage, three iterations of ten pairs produced 120
series of 2,048 exchanges at 800 × 600 and 120 of 256 at 3840 × 2160.
All three runs retained all 276,480 timed exchanges per path. The table shows
the median trial p99 in microseconds from each distribution, in run order.

| Path | Size | Import | Capture |
| --- | --- | ---: | ---: |
| Socket | 800 × 600 | 203.5 → 194.4 → 204.4 | 287.1 → 280.2 → 279.8 |
| Socket | 3840 × 2160 | 1,871.6 → 1,891.2 → 1,824.0 | 4,304.2 → 4,412.4 → 4,327.8 |
| Storage | 800 × 600 | 132.5 → 120.3 → 132.3 | 220.0 → 199.2 → 206.6 |
| Storage | 3840 × 2160 | 1,913.8 → 1,779.0 → 1,767.5 | 4,277.2 → 4,208.5 → 4,173.0 |

Use these observations for coverage and intrinsic work. The hosted
runners did not share a controlled CPU placement.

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

### Shipping configuration and registry waits

Compare the Linux test jobs in the [incremental run](https://github.com/nucleus-os/nucleus/actions/runs/49594369954)
and [framework recipe rebuild](https://github.com/nucleus-os/nucleus/actions/runs/49602533442).
Download the `collider-runs-linux-x86_64-tests` artifact from each.
Use `collider explain --from OLD --to NEW` on the run directories and
`collider report --json` on each separately. Count registry requests
across spans, without adding overlapping durations.

| Linux tests | Incremental | Framework rebuild |
| --- | ---: | ---: |
| Job elapsed | 10m21s | 24m26s |
| Executed / reused tasks | 105 / 260 | 564 / 54 |
| Registry requests | 4,547 | 12,020 |
| Elapsed after final action | 25s | 451s |
| Publications ending after final action | 7 | 343 |

The rebuild changed 363 of 365 previously resolved keys in this job.
Every changed key reached the shared framework recipe. Across Linux
jobs, 826 comparable framework tasks executed under new keys and all
826 produced the same output digests. The tests job spent 606s of its
critical path publishing, 219s uploading and 233s awaiting Swift
Collections. Its nine requests during that wait spent 226s queued.
Two Mac publishers never acquired runners. Compare like job populations
and record the time unused shares become eligible for redistribution.

Run `TestCatalogKeys/ShippingPolicy` with every output following its
key. The initial 1,642-task graph changed 97 keys for package optimization
and five for a single facade runpath. Enforce the affected products
instead of freezing graph size. Verify independent packaging edits in
`TestCatalogKeys/IndependentEdits`. An edit to the shared compiler
implementation still requires a broad run. Compare a broad run against
another broad run for publication overhead and use a separate incremental
run to check reuse. Preserve the 1,800 starts per minute limit.

### Initial registry load

The [broad rebuild](https://github.com/nucleus-os/nucleus/actions/runs/48947307745/attempts/1)
changed shared command execution. Its first attempt took 35m36s from
workflow creation to completion. Joining the ten role traces with
`collider report` gives 34m03s wall time, 1,261 absent tasks and 394 hits.
The 33m13s critical path included 17m17s executing Linux Skia and 8m10s
executing the Wayland benchmark. Within Skia, Ninja waited 5m50s for a
slot while the Wayland generator ran and then ran for 10m59s.

Across concurrent publications the traces counted 9,336 throttle retries
and 1,102 transfer restarts. The registry reported 2,000 requests per
minute. Publishing the ThreadSanitizer BinaryParsing outputs failed
after 159s with 25 throttle retries and 11 restarts across the outputs.
Sixteen tasks were blocked. The separate AddressSanitizer failure read
a Wayland peer's reply before it arrived. Both jobs passed on retry.
Recheck aggregate request pressure on the next broad rebuild and compare
the slot wait with the generator's execution interval.

The [direct import rebuild](https://github.com/nucleus-os/nucleus/actions/runs/49177913945)
reproduced the burst before pacing. Join all ten traces. Wall time was
24m12s and the critical path was 23m53s. The jobs executed 1,206 tasks
and reused 341. Publication counted 10,057 throttle retries, 1,319
restarts and three other transient retries. The Linux tests job exhausted
the upload of `GPUPerformance` locations after 167s, 22 throttles
and 11 restarts. The runtime job awaited that same key. Ten downstream
tasks were blocked across the two jobs. The other eight producers passed.
The 1,045 polls in 262 waits are separate from the publication retries.
The benchmark's critical path included a 14.8s handoff from the tests
job for `WaylandBenchmarks` objects.
For each `await` that ended in a hit, join by full key to the successful
producer's `publish` end. Use each trace's UTC start plus its monotonic
offset. Exclude waits beginning after publication and report clock
inversions separately. Of 261 successful waits, 260 spanned publication.
Their median post-publication delay was 11.98s and the 95th percentile
was 20.22s. No interval was negative.
Compare equal scopes under [publisher pacing](ci-architecture.md#registry-scheduling)
before attributing a change in elapsed time or failure rate to scheduling.

The [paced recovery](https://github.com/nucleus-os/nucleus/actions/runs/49180806204)
executed 81 tasks, reused 777 and made nine polls across three jobs.
There were no publication retries. This was a warm recovery. The Linux
tests job alone made 495 verified hits to execute seven tasks. Its
4m26s critical path included 120s publishing the first affected framework.
The three completed waits had a median handoff of 44.85s.
That queue led to [limiting job roots](ci-architecture.md#jobs) to the
unresolved tasks in the complete plan. Verify that every selected job
still resolves its required dependencies and rejects an incorrect key.

The [paced broad rebuild](https://github.com/nucleus-os/nucleus/actions/runs/49182834645)
passed all fourteen jobs in 37m11s. The ten product traces covered
35m20s wall time and a 34m56s critical path. They executed 1,211 tasks,
reused 337 and reported no retries or blocked tasks. The 225 waits
spanning publication took 900 polls. Median handoff regressed to 89.17s
and p95 to 229.24s, with no negative intervals. Summed action slot wait
was 35m04s. Publication occupied 43h08m summed over concurrent tasks.
Signing overlaps that total.

On the Linux test job's critical chain, publishing NucleusTypes took
203.7s and NucleusAppHostProtocols 222.7s. Their executions took 6.6s
and 1.2s. The benchmark job received its Wayland executable 14.5s after
publication. ThreadSanitizer spent 270.7s publishing its NucleusTypes.
This run paced requests in arrival order.

The [downstream priority run](https://github.com/nucleus-os/nucleus/actions/runs/49190805746)
kept the same 1,800 requests per minute. The workflow took 36m04s and
failed two checks. All ten product traces completed, covering 34m26s
with a 33m58s critical path, 1,210 executions, 337 hits, one failed test
and no blocked tasks or registry retries. Of 2,367 shared output slots,
2,362 digests matched. The Android host tree and AAR changed with the
[driver mapping](#android-chain). The remaining three differences were
benchmark measurements. The removed 301 location archives and one
missing pass record also reduced publication work. Keep those differences
and runner variation in view when comparing schedules.

| Measurement | Arrival order | Downstream priority |
| --- | ---: | ---: |
| Handoffs spanning publication | 225 | 139 |
| Polls | 900 | 522 |
| Median / p95, all handoffs | 89.2 / 229.2s | 56.4 / 341.5s |
| Median / p95, 122 common pairs | 106.7 / 229.2s | 53.3 / 341.5s |
| Runtime median / p95 | 102.0 / 237.2s | 158.8 / 351.0s |
| Benchmark median / p95 | 75.3 / 132.6s | 43.6 / 96.4s |
| Summed publication | 43h08m | 70h48m |
| Summed action slot wait | 35m04s | 1h31m53s |

Match by producer task and consuming job across runs and by verified
key within a run. Neither run had negative intervals. Publishing
NucleusTypes and NucleusAppHostProtocols took 15.7s and 20.6s in the
Linux tests job. ThreadSanitizer published NucleusTypes in 25.4s.
Publishing the benchmark executable itself rose from 37.0s to 217.7s,
but it finished 1,347s into the producing job, down from 1,467s.
Its handoff took 9.9s. The longest wait after publication was 367.2s
for runtime assembly to receive GPUPerformanceC in three polls.

Each registry operation takes multiple turns. In
`TestVerificationUnderSustainedPublication` run four writers with 32
requests each against a reader needing four consecutive round trips.
At one start per second, permitting seven bypasses per oldest grant
took 48s to serve the reader. Permitting one took 24s in ten trials.
All 132 requests still took 131s. The independent producer fixture
retained its 8s bound.
Require lower handoff delays including the tail, no starvation and
no unexplained critical path or resource regression.

The two failures were the [editor timeout](#matched-check-timings)
and a race in the Linux session fixture. The fixture now publishes a
replacement PID before the configuration marker. Verify both replacement
children after compositor restart. The focused test passed 20 repetitions
and all 30 session tests passed with three repetitions and again with
one. The [follow-up](https://github.com/nucleus-os/nucleus/actions/runs/49194867385)
passed both race suites, hygiene, planning and the Linux test job.
Only five tasks executed, the two fixture and test compiles, their
links and the test. The job reused 58 verified products.

The [alternate-start rebuild](https://github.com/nucleus-os/nucleus/actions/runs/49198075247)
passed all fourteen jobs in 36m06s, 12,235 runner seconds. Ten traces
covered 34m12s with a 33m57s critical path. They executed 1,211 tasks,
reused 337, published 3,485.1 MiB and recorded no retries, blocked tasks
or clock inversions. Summed publication took 66h27m and slot wait 1h38m20s.
Of 2,367 shared outputs with the priority run, only three benchmark
results and the four object and program trees of the corrected session
fixture and tests changed. The additional output was their pass record.

The 159 handoffs took 716 polls, with median 116.9s and p95 314.8s.
For 126 common pairs the median rose from 58.3s to 111.9s and p95 fell
from 341.5s to 322.1s. The benchmark job had 80 waits at 58.9s and
135.4s. The executable arrived 14.7s after publication. The attested
Wayland result `664c330e757b` retained the [full-image workload](#phase-5-scheduling-trials)
and executable digest. The lane ran for 559.0s with 276,480 exchanges
on each path. The SDK release, both slices and release checks executed.
Both staged consumers were verified hits.

### Runtime assembly

Compare the Linux tests and runtime jobs in the three paced rebuilds.
In each, all 205 runtime prerequisites had the same keys in the tests
job. That job executed 200 of them. Only assembly was unique to the
runtime job. In every run it fetched the same 93 trees, 132,186,624
bytes. The transfers took 123.8s, 123.8s and 124.4s of the 124.2s,
124.2s and 124.6s spent executing assembly. Look for `transfer` spans
on the producers inside the consumer's `execute` interval.

Reserving alternate starts for the oldest request changed runtime's
median and p95 handoff from 158.8s and 351.0s to 253.6s and 326.6s.
For the 44 common pairs the medians were 229.9s and 256.0s. This
missed the handoff target. The registry queue cannot remove the cost
of reading an entire build on another runner.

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

The [combined rebuild](https://github.com/nucleus-os/nucleus/actions/runs/49202431851)
passed all thirteen jobs. The same aggregate ceiling of 1,800 requests
per minute applied. Use the [handoff procedure](ci-diagnostic-artifacts-contract.md#reports)
on all nine product traces. All 95 waits joined uniquely without clock
inversions. All 1,211 executions completed without duplicate work,
blocked tasks or registry retries. Both SDK slices, release checks and
release assembly ran. Both consumer records were verified hits. Two
subsequent plans agreed on 1,232 keys and selected no jobs.

| Measure | Separate runtime | Combined |
| --- | ---: | ---: |
| Verified hits / polls | 337 / 716 | 132 / 585 |
| Median / p95 of all handoffs | 116.9 / 314.8s | 45.2 / 120.9s |
| Median / p95 of 90 common pairs | 58.9 / 134.4s | 46.3 / 120.9s |
| Summed publication / slot wait | 66h27m / 1h38m20s | 65h34m / 41m24s |
| Workflow runner seconds | 12,235 | 10,626 |
| Trace wall / critical path | 34m12s / 33m57s | 35m12s / 34m28s |
| Workflow elapsed | 36m06s | 37m11s |

Against arrival order the same 95 pairs improved from 78.2 / 132.2s.
The longest remaining handoff was 134.4s for a package prerequisite.
Transfer fell by exactly the 132,186,624 assembly bytes. Of 2,368
output slots, 2,365 matched. Only the three benchmark measurements
changed. Recheck both the surviving pairs and the total runner work
when changing placement. The longer elapsed time followed the benchmark
job, which finished last in both runs.

### Shared dependency delivery

The [Phase 8 run](https://github.com/nucleus-os/nucleus/actions/runs/49457176680)
rebuilt framework products for a lane change. The benchmark job spent
17m21s between starting Collider and starting its first compile. Its
117 shared hits incurred 551 requests during waits. The Wayland program
fetched 55 compile and link inputs with 281 seconds of dispatch wait.
The three measurements ran for 40.6 seconds combined.

The [first run after separating the recipes](https://github.com/nucleus-os/nucleus/actions/runs/49462085174/attempts/1)
also selected nine product jobs with 200 initial misses. From each
job's Collider start, the Linux test job published `WaylandTestSupport`
at 6m18s, down from 16m43s. The benchmark job started compiling at
12m28s, down from 17m21s. Its 113 transfers overlapped prerequisite
waits. The last Wayland input arrived at 12m42s, down from 20m43s,
even though concurrent dispatch waits summed to 876 seconds. The job
spent about 16 minutes on the runner, down from 22m48s. The Linux test
job used 7,800 publication requests for 569 products, down from 8,301.
The attempt ended after 22m15s when a Rekor lookup timed out during
address sanitizer publication. The [retry](https://github.com/nucleus-os/nucleus/actions/runs/49462085174/job/152271427985)
executed and published only the two missing tasks. Compare successful
jobs individually. The retry cannot establish a cold duration.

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

The new critical path spent 888 of 899 seconds executing Android tasks,
including 722 in bindings. The six other jobs together finished in
584 seconds. The prior critical path spent 924 seconds uploading and
publishing. Neither run retried a throttled request. Summed waits
overlap. Higher slot contention accompanied earlier readiness for work.

Using the [handoff method](ci-diagnostic-artifacts-contract.md#reports),
58 waits had a 121s median and 174s p95 before the change. The new
48 waits had a 12.6s median and 44.4s p95. Neither set had late starts,
missing or ambiguous matches or inversions. For 37 common pairs the
median fell from 126.6s to 20.4s and p95 from 165s to 46.6s. Recheck
lookup scheduling if these delays determine elapsed time. Repeat on
cold content and narrow edits before generalizing the broad result.

The benchmark job accounted for 43 of the 48 waits. Its 113 requests
spent 1,873 of 2,132 summed wait seconds queued for dispatch. These
intervals overlap and include time before publication. Reweight the
jobs using the signed result costs in the [CI architecture](ci-architecture.md).
From `collider/`, run
`collider --go-tool test -v -count=1 -run TestBroadPublicationBudget ./internal/cijobs`.
The cold catalog assigned the benchmark job 209 starts per minute for
nine tasks and 117 shared products. Nine jobs received 1,796 starts per
minute in total. A single macOS product job held 304 tasks. Check the
actual distribution on the next comparable hosted rebuild. The cold
plan alone cannot establish the change in matched p95 or runner time.

To check the tradeoff, sum requests by job in the signed result run.
For a continuously busy queue at its initial grant, the span between
first and last dispatch is `60 × (requests − 1) / startsPerMinute`
seconds. Using the cold catalog immediately before and after reweighting,
536 benchmark requests at 90 then 209 starts per minute span 357 then
154 seconds. The 3,107 Linux test requests at 542 then 492 span 344
then 379 seconds. Check both jobs on the next broad run. These are
fixed-demand estimates. Real jobs overlap execution, change poll counts
and return capacity.

For narrow edits, compare execution with the rest of the critical path
using `collider report --json RUN_URL`. Group `critical` by `span`.
The [Wayland edit](https://github.com/nucleus-os/nucleus/actions/runs/48951321663)
executed six tasks and reused 717 results. Execution took 55 of 86
seconds, publication 26 and verification three under the older transport.
The [SDK build](https://github.com/nucleus-os/nucleus/actions/runs/49620988921)
executed five tasks and reused 167. Execution took 181 of 197 seconds,
including 151 for documentation. Upload and publication took five seconds.
Both spent most trace time executing. Their different products and
transports preclude a matched speed comparison. Check provider startup
and mandatory jobs separately when judging end-to-end time.

### Linux environment and publication comparison

Compare the [Foundation run](https://github.com/nucleus-os/nucleus/actions/runs/49231934170)
and the [graphics run](https://github.com/nucleus-os/nucleus/actions/runs/49359702360).
Both finished with the Wayland benchmark. The elapsed time rose from
27m57s to 38m35s. On the Linux tests runner the same 177 MB of Ubuntu
archives took 7s and 511s to acquire. From the first Collider event on
that runner to starting the measured program took 1,108s and 1,067s.
The program itself took 385s and 569s. The jobs ran concurrently.
Do not add the benchmark runner's prerequisite wait to the time spent
producing those prerequisites.

In the graphics run the Linux tests job executed 290 tasks and hit
167 products. It dispatched 1,616 upload requests and 4,930 publication
requests. Every publication used 17 starts. At 491 starts per minute,
the writes alone required over 13 minutes of dispatch capacity.
The objects upload, objects publication and executable publication
on the critical path took 310.6s. Their 40 requests spent 287.6s queued
and 21.3s reaching headers. Handoff then took 8.8s.

Repeat with the [prepared environment](ci-architecture.md#build-roles).
Check a cold preparation, an exact restore, the archive set and offline
activation. Change the image or role to require a fresh preparation.
Compare plan, jobs and run records. Changing placement or pacing leaves
all task keys intact. A measurement source edit reaches its objects,
program, measurement and the budgets test, keeping the libraries reusable.
Verify proof failure and cancellation before relying on any timing result.
Compare request counts by operation, returned shares, publication retries
and the final critical path on equal selections. A single publisher
cannot qualify redistribution across runners.

Holding the original job assignments fixed, count each executed task
as a write and each hit as a prerequisite read. Applying the initial
allocation to the graphics run raises Linux tests from 491 to 624
starts per minute and leaves the benchmark with 101 of its original
104. The same replay on the Foundation run gives Linux tests 653
instead of 501. These counts exclude redistribution and say nothing
about elapsed time.

The [cold preparation](https://github.com/nucleus-os/nucleus/actions/runs/49370616109/job/151942197777)
on image `20261129.15.1` acquired 177 MB in 4s and saved the
1,189,452,898-byte role. [Hygiene](https://github.com/nucleus-os/nucleus/actions/runs/49370616109/job/151943215477)
restored it and activated the packages offline in 74s including 38s
for restore. Disposable hosts still register packages and run triggers.

Compare [timing reports](../graphics/render-benchmarking.md) with the
trial files, excluding the distributions. Keys `e6a92e38cd8c` and
`5991f8449bc1` retained 1,413,120 exchanges. Raw round trips summed to
246.4s and 328.7s. The remaining 138.7s and 240.5s include setup,
warmup, validation and reporting. These two executables differ. Neither
the original phase timings nor the cause of the variation can be
reconstructed from those trial files.

During a hosted Ubuntu rollout, compare the runner image in each job's
setup log with its Linux role cache key. The [Linux test job](https://github.com/nucleus-os/nucleus/actions/runs/49870094172/job/153678121216)
ran image 20261214.36.1 and restored 20261129.15.1. Offline activation
rejected the mismatch before tests. Require an exact hit or preparation
for the consuming runner's image, successful offline activation and the
original planned product keys. A full product hit still skips activation.

The [instrumented run](https://github.com/nucleus-os/nucleus/actions/runs/49373861173)
restored the exact prepared role. Hygiene spent 64s restoring and
activating it. The benchmark job hit 91 products and executed only
Wayland objects, the executable and the measurement. Its four actions
ran serially. Linking started at 55.94s before objects publication
finished at 60.16s. Measurement started at 56.47s before executable
publication finished at 65.58s. The single publisher recorded 118 tag
requests, 643 proof reads, 172 transfer requests, 18 upload requests
and 51 publication requests without retries. The three dependent
products signed separately. This selection exercises local consumption
but cannot measure savings from batching or returned capacity.

For key `cad5824d0767`, verified retrieval reproduced all 1,413,120
exchanges. The 478.89s action contained 478.84s of series time.
Round trips accounted for 282.39s, validation 131.39s, warmup 46.50s,
JSON encoding 2.07s, writes 0.93s, distributions 0.17s and other work
15.40s. The two 4K series accounted for 121.20s of validation.
The local run (`48c2e2338f65`) also reconciled every trial and took
378.23s across the series, including 85.02s of validation and 37.11s
of warmup. Keep the original workload and validation coverage when
comparing hosts.

### Routine Wayland sampling

The [shorter run](https://github.com/nucleus-os/nucleus/actions/runs/49377499157)
also executed three tasks and hit 91. Key `1693e313543b` took 23.78s
in the benchmark action. The five series recorded 13.52s in exchanges,
0.235s in validation and 1.05s in warmup. The remaining time included
8.83s outside the named intervals. The local action took 14.5s.
These figures compare the cost of collecting different sample sets.
They do not establish a change in server performance.

For both archives from the shorter run, verified summaries cover 15
cases, three iterations and 36,864 samples. For each case, recompute
throughput and both nearest-rank p99s from each trial and compare their
medians with the [routine summary](../graphics/render-benchmarking.md#wayland-protocol-measurements).
Check the sample counts and reconcile the five timing reports. The full
pixel comparison and cleanup checks still run for each applicable trial.
Use matched trials for rare stalls or a decision about a small regression.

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

The [independent generator run](https://github.com/nucleus-os/nucleus/actions/runs/49626484967)
reused Android Skia and executed four tasks. The generator took 124.7s
and bindings 76.8s, together replacing 722s in the broad run. The host
took 47.8s and Gradle 71.8s. Execution occupied 321 of 326 trace seconds.
The job took 421s including setup. The bindings, host, import evidence
and AAR retained their digests. Different concurrent workloads prevent
attributing the entire change to the recipe.

Two local checkouts produced identical generator archives. The hosted
archive differed even though the Swift release matched. GNU gold and BFD
laid out the executables differently. Even with BFD, ELF imports included
`cosh@GLIBC_2.44` locally and `cosh@GLIBC_2.2.5` on the declared baseline.
Compare generator bytes only with matching host package keys. Across
host baselines compare the generated bindings and downstream products.
LLD crashed the static build configuration plugin twice on Linux. Recheck
that plugin and JNI extraction before changing linkers.

The [host package key change](https://github.com/nucleus-os/nucleus/actions/runs/49628667557)
selected just the Android job. Four tasks were unresolved in the plan.
The generator executed in 209.9s and bindings in 106.3s. The bindings
tree remained `6775688a7bfc`, so the host and Gradle project resolved
as hits alongside Skia. Execution occupied 316 of 321 trace seconds
and the job took 413s. Two isolated local caches produced generator
tree `a36e47fc0167` under one host key. The hosted generator tree
`e460c6a20ab5` had a distinct key. Both executables matched the previous
hosted versions after stripping their compiler stamps. The two hosted
trials demonstrate reuse and substantial variation in compile time.

The [19m59s run](https://github.com/nucleus-os/nucleus/actions/runs/49392375757)
spent 14m29s building the combined Swift package and 1m35s verifying
the Android project. Record the generator, runtime compiles, extraction,
destination package and Gradle verification separately after the split.

In [the split build](https://github.com/nucleus-os/nucleus/actions/runs/49402502715/job/152056262398)
the cold Linux generator took 596.4 s. Extraction took 0.1 s, runtime
compilation and linking 72.7 s, destination SwiftPM 58.7 s and Gradle
84.1 s. Linux reproduced the published bindings tree `4ab745125bf9`,
host tree `4dbddcfa7faa`, imports `ef9f5c1cb29f` and AAR `4727161b60df`.
The generated Java and Swift matched the earlier package-based runtime
trial. Both runtime libraries exported the same symbols and required the
same shared libraries, with 16 KiB load alignment.

The following measurements describe the previous combined build.

In the direct import rebuild the Android host spent 0.18s preparing
the SDK, 9.22s resolving the package, 833.38s in Swift Build and 1.48s summed over
compiler import checks. Host publication took 10.57s including signing.
The project consumed the host in the same job. Gradle verification took
93.68s and project publication 8.85s. The host and project each ran
once. Preserve the package build log to separate Swift, native and JNI
work inside Swift Build. The enclosing action cannot attribute that cost.

For a cold Swift Build breakdown use a fresh checkout. Run
`collider build android.host --reproduce --await 1m` with a verified
prebuilt Skia product. Inspect Swift Build's `XCBuildData/build.db`
under `.nucleus/swiftpm/android-arm64/out/Intermediates.noindex` after
the command exits. For the measured iteration join `rule_results.key_id`
to `key_names.id`. Sum `end - start` for Swift driver job execution
records, separating Linux host tools and destination compiles. Count
CompileC, Ld and Generate Java wrappers commands separately. Exclude
dependency nodes and driver planning. The sums overlap.

In a Linux checkout with fresh SwiftPM state at the same host key as
the protected build, Swift Build took 238.9s. Its 43 Linux Swift jobs
totalled 295.82s, 16 Android Swift jobs 83.81s, 16 native compiles
10.86s, links 5.26s and JNI wrapper generation 0.15s. The largest
Swift job took 130.12s. A concurrent build occupied the workstation
for part of this run. Compare the work breakdown within this run only.

The forced warm replay took 54.1s. Restaging the package triggered 13
destination Swift compiles and 11 native compiles with unchanged inputs.
The generated Java and executable sections matched the hosted build,
but source and SDK paths, module hashes and debug metadata differed.
Retain source debug information. Remap paths in both languages, disable
incremental LLVM hashes and omit Clang module breadcrumbs. Preserve
identical files in the staged package and replace changed inputs,
including the manifest and pins. Remove undeclared files.

On the same machine after remapping, the two checkouts with separate
cache roots agreed on the host tree and import evidence. With stable
staging, rerunning the host action took 3.1s and 3.0s inside Swift
Build. The first recorded no compile or link commands. Gradle verification
took 6.9s and 6.3s. Both checkouts reproduced all three keys and all
four digests including the AAR. Use a fresh result cache with the same
SwiftPM scratch directory to distinguish this from a complete cache hit.

Repeat in a new checkout outside the home directory with a separate
account cache. Run `collider setup --install` and verify the Tracy,
Swift Java and JNI core submodules. Before setup covered Tracy, the
fresh checkout omitted 88 input files and the Tracy bridge compile
failed to find `TracyClient.cpp`. Initializing the missing submodule
preserved both local packages and restored the host key.

At `1757ae3f`, the hosted and developer builds still disagreed on the
host tree. The same library code carried different DWARF line tables.
With checkout and NDK under a common parent, Swift split two inlined
C++ header names before remapping. Pass `-file-compilation-dir` to
the driver. A frontend-only override preceded the driver's own value
and had no effect. The two local checkouts then produced host key
`77f9d988ab69`, project key `43d4901648f1` and identical digests for
Skia, imports, the library tree and AAR. The second checkout's warm
repeat ran no actions.

The [hosted rebuild](https://github.com/nucleus-os/nucleus/actions/runs/49187058007)
verified the entire plan and selected only Android. All three keys and
four digests agreed with both developer checkouts. Run
`collider build android.host android.project --reproduce --await 1m`
to materialize the verified Skia prerequisite and rebuild both named
outputs. The warm Swift Build took 2.9s and Gradle verification took
6.1s. Both products reproduced the attested results, including library
tree `13094d84ea0d` and AAR `767449f92889`. This checks packaging.
Device lifecycle checks remain separate.

The [indexed checkout rebuild](https://github.com/nucleus-os/nucleus/actions/runs/49190805746/job/151325427686)
changed the host and project keys to `fb29900dac5f` and `fc5a6b0a1654`.
All four output digests matched the preceding build. Hosted Swift Build
took 726.6s. Reproducing both products through the verified store took
2.9s in warm Swift Build and 6.0s in Gradle verification.

The [dependency enforcement rebuild](https://github.com/nucleus-os/nucleus/actions/runs/49198075247/job/151349027647)
produced keys `55eec02268e8` and `341d63b4de26` with the same four
digests. Hosted Swift Build took 570.2s. Local reproduction against
the attested keys repeated all four digests, with 2.9s in warm Swift
Build and 6.0s in Gradle verification.

The [assembly comparison](https://github.com/nucleus-os/nucleus/actions/runs/49202431851/job/151363120175)
repeated the four digests at keys `47336454c113` and `a73b08264510`.
Hosted Swift Build took 839.4s. The host and project again reproduced
the attested results locally in 2.9s of Swift Build and 6.0s of Gradle
verification. Keep the variation in hosted compiler time separate from
queue delay.

### Swift test compilation

On Linux at `8b2b4bc8` with the proposed recipes, compare the
`framework.UITests.objects.release.linux-x86_64.compile`
action and the suite action separately. Exclude checkout locks, product
lookups, prerequisites and linking. Keep the libraries at `-O`.

| Test source flags | Compile | Run |
| --- | ---: | ---: |
| `-O`, one primary per invocation | 80.9 s | 5.5 s |
| `-O`, four batches | 72.4 s | 5.4 s |
| `-Onone`, four batches | 40.3 s | 8.1 s |
| `-Onone`, four batches, final recipe | 40.5 s | 5.6 s |

With the same recipe, text editing, Linux compositor renderer and
Wayland runtime tests compiled in 2.1, 19.4 and 28.3 seconds respectively.
All four suites passed. These are workstation action times with shared
machine load. Compare hosted actions on the same runner class separately.
Repeat after Swift driver changes or if suite execution grows enough to
offset compilation savings. The framework reproduction test checks more
primary files than batches across cold release and address builds.

The [cold recipe run](https://github.com/nucleus-os/nucleus/actions/runs/49402502715)
took 23m48s. All 14 jobs passed. Its seven Linux product jobs executed
1,227 distinct task names and key prefixes. Compare individual release
compile actions against the [earlier run](https://github.com/nucleus-os/nucleus/actions/runs/49392375757)
because the recipe change invalidated more products.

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

In [run 49392375757](https://github.com/nucleus-os/nucleus/actions/runs/49392375757)
the seven Linux product jobs executed 474 distinct tasks. No task and
key prefix appeared twice. The 121 framework compile actions covered
77 release, 18 address, 11 thread and 15 undefined configurations.
Each module and configuration pair compiled once. Count nested SwiftPM
builds separately, including the independent SDK consumer. Revisit
assignment if two lanes execute the same resolved task.

Both macOS product jobs became eligible at 21:05:28 UTC. Tests waited
304 seconds and the other product job waited 604 seconds. Across 32
`xcode-27` jobs in 16 successful runs the median delay from job creation
to start was four seconds. Only one other job exceeded 47 seconds,
a [Collider job](https://github.com/nucleus-os/nucleus/actions/runs/49373861173)
that waited 603 seconds. Compare job creation and start timestamps
before changing workflow dependencies. The timestamps cannot identify
the runner provider's reason for a delay. The cold recipe run repeated
the delay. Both Mac product jobs waited 310 seconds and started at the
same second on separate runners.

The [warm test edit](https://github.com/nucleus-os/nucleus/actions/runs/48950878630)
took 3m51s. The Linux tests and AddressSanitizer jobs executed nine
tasks and reused 714 results across their two traces. Each of the
session release, Wayland release and Wayland address builds compiled
test objects, linked and ran its suite. No publication retries occurred.
Six more role jobs started and found no work. The planning runner had
substituted its installed tool versions before checking products.

With declared toolchains the same warm revision resolved all 1,281
keys and selected no jobs. The complete JSON occupied 158,443 bytes.
Its gzip and base64 representation occupied 73,000 bytes, within the
Linux environment entry limit. Repeat with `collider ci jobs` on a
host missing declared tools. Compare job selection and key coverage
against the hosted plan. A local `collider plan` still accounts for
the host's installed tools.

The [Wayland test change](https://github.com/nucleus-os/nucleus/actions/runs/48951321663)
selected only the predicted Linux tests and AddressSanitizer jobs.
Their traces show 717 hits and six executions, the test compile, link
and run in each configuration. The workflow took 4m15s with the
macOS Collider check finishing last. The reduction in scheduled jobs
establishes a saving in redundant work. These runs do not establish
a reduction in elapsed time.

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
both Collider jobs ran. Use this and the warm Wayland edit above as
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

The [intervening push](https://github.com/nucleus-os/nucleus/actions/runs/49180806204)
received HTTP 403 on anonymous coverage lookup and required all checks.
The read-only planning token resolved the next lookup. The success-filtered
index still returned an older baseline while the push history listed
the completed revision. Read recent pushes and select a completed success.
Check the jobs and full trees before projecting reuse. The maintainer
account did not exercise external contributor approval.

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

The first [Linux check](https://github.com/nucleus-os/nucleus/actions/runs/49190805746/job/151325237082)
hit the navigation test's one-minute limit during index synchronization.
Eight consecutive Linux runs constrained to four CPUs and the four
fork runs above passed. Keep editor messages and the context error
on failure. The two-minute bound includes the cold compiler cache.
These observations do not identify the cause of the timeout.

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

Publication takes the same refusal, which the planner's tests hold. A
Linux host differs from its role only in the host packages a task names
when it runs on the host itself: an Ubuntu 26.10 host whose packages are
newer than the declared ones builds every task that runs in a root under
the declared keys, and runs the SDK consumer check and the device lanes
under its own. `collider setup` lists each fact as declared and as the host
has it: a package declared by its upstream version matches every Debian
revision of that version.

With both roles on Swift 6.4.4, run `collider setup` and compare the
plan and resolved keys for each role's `sdk.consumer`, `sdk.release-check`
and headless Foundation lane. Run `android.project` and the Wasm comparisons
on Linux. Check that Swift compiles use the new toolchain and that
unaffected native inputs remain reusable.

Mac run `20261217T052043.098Z-2575677196` matched Xcode 27.3 build
`27C47` and the installed Metal toolchain. Linux run
`20261217T052047.460Z-282336947` matched Swift and the NDK. Its Ubuntu
packages still differed. Both SDK consumers and release checks passed
without changing public descriptors. Linux reused both Skia prebuilts
and verified the Android project with the matching Swift SDK.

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

Before the environment, the same check at `97646b24` found three inputs
that no key named.

| Input | Evidence | Reach |
| --- | --- | --- |
| The toolchain's directory | A C object and a Swift object differed. The stored line table names `/home/runner/.cache/nucleus/linux-role/swift/usr/lib/clang/21/include` and the rebuilt one `/opt/swift/usr/lib/clang/21/include`. With the toolchain moved to the runner's path both reproduced. | Every compile. A release identifies the toolchain, and a developer's installation of that release under another directory writes other bytes under the same key. |
| Ubuntu's architecture variant | The libwayland scanner differed in its build ID and one byte of `.note.gnu.property`: the stored one needs `x86-64-v3`. The hosted image installs the `amd64v3` variant of each package under the version the `amd64` one carries. With `APT::Architecture-Variants "amd64v3"` and `libc6-dev` reinstalled, `Scrt1.o` carried the marker and the scanner reproduced. | Every linked executable. The loader refuses each on a processor below x86-64-v3, a requirement no document states. |
| ICU's development headers | `skia_text_backend.cpp` did not compile: Skia's `unicode/uchar.h` includes `unicode/utypes.h`, and no search path named Skia's ICU. The hosted image and both workstations install `libicu-dev`, which the role never declared. | The text backend, the 28 tasks behind it and the SDK's Skia bundle, on a host and for an SDK consumer alike. `b87fdcc2` compiles and exports Skia's own ICU headers. On that revision a host without `libicu-dev` built the backend and the bundle, and built and ran `sdk.consumer`. |

With all three supplied, 1,213 of the 1,354 tasks the role then hosted
reproduced. The ten browser checks failed on the host's missing libraries,
Gradle downloaded its distribution and dependencies during its action,
and an Ubuntu 26.10 workstation that differed in 21 of the role's 45
packages built every Linux task under keys of its own. The roots removed
each: the reproduction above ran with the toolchain in the account's
cache, the archive's `amd64` packages, no ICU package, the browser's
libraries from their tree and Gradle offline.

### Linux environment baseline

The [Linux environment](collider-architecture.md#linux-environment)
replaced what a host installed with verified trees. These are the costs it
is compared with, read on 2026-12-17 before it landed.

| What a host held | Download | Extracted |
| --- | --- | --- |
| The role's packages on a base Ubuntu 26.04, 492 beyond the image | 493 MB | 2,125 MB |
| The Swift toolchain | 1,123 MB | 3.6 GB |
| The Android NDK | | 2.3 GB |
| The Android platform, build tools and command-line tools | | 774 MB |
| JDK 17 | | 263 MB |
| Node | | 386 MB |
| Gradle's distribution and dependencies, in the caller's home | | 971 MB |

A hosted job restored the role's 1,189,452,898-byte cache and activated it
offline, in [74 seconds](#linux-environment-and-publication-comparison) of
which 38 restored it. The Android job also restored Gradle's distributions
and dependencies from a workflow cache that no key named. The
workstation's account cache stood at 34,194,722,816 of its 34,359,738,368
bytes, 27.21 GiB of them products, and the product store at the
[measure below](#product-store-inventory).

The [trial](#measuring-a-build) at `e01ee509` built
`test.HeadlessFoundationTests.linux-x86_64`, the Skia Graphite bridge, the
text backend and `android.project` on the 26.10 workstation under its own
keys. Its seed of 2,077,548,661 bytes held the downloads, the Swift
Android SDK, both Skia prebuilts, the package sources and the Android
bindings. No other build ran.

| Measure | Cold, two trials | Warm |
| --- | --- | --- |
| Wall | 9.3 s, spread 0% | 1.1 s |
| Tasks | 17 executed, 3 cached, 2 fetched | 20 cached, 2 fetched |
| Executed work | 14.8 s | none |
| Compile actions | 8.0 s | |
| Transfer | 246.5 MiB in 2.1 s | |
| Account cache growth | 120,856,041 bytes | |
| Checkout `.nucleus` | 335,405,572 bytes | |

`android.project.verify` took 6.1 s of the cold build because the
workstation's Gradle home already held everything it downloads, a cache
outside both budgets.

Starting a program in the sandbox of that day, which bound the whole host,
took 4.4 to 4.7 ms against 2.1 ms without one, over 300 starts each. A sandbox
that unshares every namespace and binds 25 directories read-only took 8.3
to 8.7 ms. The full Linux reproduction started 2,085 sandboxes.

### Linux environment prototype

The prototype built the baseline's selection in roots made of fourteen
pinned trees, with no directory of the host's system, before the roots
became the build path. Repeat the check this way to compare a change to a
tree, the root or a recipe that runs in one across hosts, accounts and
checkout paths.

1. Seed an account cache: assemble every tree and build both Skia
   prebuilts, the package sources, the Android generator, its bindings and
   the Android host library, which the baseline fetched.
2. Build the selection twice from a copy of the seed in an emptied
   checkout, then once more warm.
3. Build it from a seed with no extracted tree, and in a second checkout
   at another path.
4. In an Ubuntu 26.04 container that holds the role's packages, build
   everything in step 1 and the selection from the acquired bytes alone,
   as another account, with no Swift toolchain on its path and a checkout
   it does not own. Build the selection from the seed in a container that
   holds the `amd64v3` packages.
5. Compare each build's `--results` by key and output digest.

On 2026-12-17 the workstation ran Ubuntu 26.10 with 3,441 packages and a
Swift toolchain under the account's home. Another track's builds and the
desktop's applications shared it, at a load of 3 to 8.

| Build | Tasks | Keys and output digests |
| --- | --- | --- |
| Two cold builds, the warm build and a cold account on the workstation | 34 | Equal |
| A second checkout at a longer path | 34 | Equal |
| Everything from acquired bytes in the 26.04 container: 14 trees, both Skia prebuilts, the Android generator, bindings and host library, and the selection | 40 | Equal to the workstation's |
| The selection in the `amd64v3` container | 34 | Equal |

| Measure | Limit | Prototype |
| --- | --- | --- |
| Cold build | Within a tenth of 9.3 s | 31.8 s and 33.6 s, of which `android.project` is 30.4 s. The work beside it took 7.9 s against the baseline's 6.6 s. |
| Warm build | Within a second of 1.1 s | 1.5 to 1.8 s in three builds and 3.2 s in a fourth. No action ran and no tree was extracted or hashed. |
| Sandbox start | 10 ms | 4.0 to 4.1 ms in a root of four layered trees, against 4.2 to 4.3 ms in the sandbox it replaced and 1.9 ms without one, over 300 starts each |
| First acquisition without Android | 1,616 MB | 1,558 MB: 434 MB in 479 packages and the 1,123 MB toolchain |
| Hosted restoration for a job | 1,189,452,898 bytes and 74 seconds | Measured by the [replacement](#linux-environment-replacement). |
| Extracted trees | 10.2 GB | 9.06 GB |
| A checkout holds no copy of a tree | | `.nucleus` held 337,211,034 bytes after a cold build, against 335,405,572 |

A warm build is 34 lookups in the product store, one behind another along
the dependency chain, and 12 of them are for trees. A lookup took 0.1 s at
the median and 2.3 s at worst, for a tree in the slow build. A tree the
checkout declares by digest needs no lookup.

`android.project` took 6.1 s in the baseline because Gradle reused its
home and its task cache, which no key names. In the root Gradle starts
from an empty home and resolves 557 pinned artifacts from the Maven tree.
The host's own Gradle took 1 m 06 s from an empty home, downloading, and
13 s with its dependencies resolved and its task cache off. A hosted
runner takes 1 m 10 s to 1 m 40 s for the same action today.

The seed took 4 m 20 s. Two trees were not yet acquired: the Node tree's
22 packages took 258 s and the browser tree's 50 took 108 s, one request
after another. `snapshot.ubuntu.com` answered two of three sampled
requests with `503` and took 1.7 to 10.6 s over each. The other seven
package trees assembled in 0.7 to 1.9 s each from acquired bytes, the
toolchain in 30 s and the NDK in 16 s. Storing the seed's products took
34 s for 9,187 MiB, the 14 tree archives nearly all of it, and a cold
account took 9 s to extract the 8,337 MiB the selection reads, 11 trees
among them. A host therefore holds each tree twice.

| Tree | Download | Extracted |
| --- | --- | --- |
| Nine package trees, 503 packages | 560 MB | 2,154 MB |
| The Swift toolchain | 1,123 MB | 3,766 MB |
| The Android NDK | 739 MB | 2,348 MB |
| The Android platform and build tools | 133 MB | 283 MB |
| Gradle | 140 MB | 156 MB |
| The Maven repository, 557 artifacts | 353 MB | 353 MB |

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

| Measure | Hosted | [Baseline](#linux-environment-baseline) |
| --- | --- | --- |
| Preparation on a miss | 3 m 08 s. `collider environment verify` fetched every file from its origin and matched sixteen trees with the lock in 2 m 27 s. | |
| The role's caches | 3,009,216,330 bytes of fetched files and 50,369,114 bytes of host packages | 1,189,452,898 bytes |
| Restoration in a job | 50 s: 33 s for the fetched files, 2 s for the packages and 15 s to activate them | 74 s, 38 s of it restoring |
| `android.project.verify` | 1 m 00 s from an empty Gradle home, offline | 71.8 s and 93.7 s in the [Android chain's](#android-chain) runs, with a workflow cache of Gradle's home |
| Assembling all sixteen trees | 64 s, before the Collider check's tests | |
| Free disk after a job, of 145 GB | 73 GB after the Android job, which held 7.5 GB of trees. 74 GB with every tree, 77 GB after the build job and 81 GB after Tracy's. | |
| Jobs | The build job took 20 m 35 s, the test lanes 17 m 41 s, the sanitizers 14 m 33 s to 15 m 56 s, Android 11 m 31 s, the benchmarks 7 m 28 s and Tracy 3 m 19 s. | |

The run failed in two places a workstation had hidden. The suite that
starts sessions runs on the host, and its supervisor reads AT-SPI's bus
configuration from `at-spi2-core`, which the role had dropped with the
packages the test tree now holds and which a desktop installs: every
supervised session ended in an internal failure. The role declares the
package and the lane names it. The Collider check had each test assemble
the trees it read, to spare a disk this run shows 73 GB free on. A test
runs under the race detector, where unpacking the toolchain outlasted the
navigation test's two minutes and the `framework` and `release` packages
took 285 s and 252 s. The check assembles the trees first.
[Run 50204475890](https://github.com/nucleus-os/nucleus/actions/runs/50204475890)
at `bbde6657` passed both: the Collider check in 3 m 28 s and the session
lane in a job of 2 m 21 s. Its `reproduce-linux-x86_64` job rebuilt the 88
tasks the Linux release reads on another runner and matched every stored
output.
[Run 50207416117](https://github.com/nucleus-os/nucleus/actions/runs/50207416117)
at `58b7d558` was the first protected attempt to close complete on the
environment, with a product for each of the 1,652 hosted tasks and all
three releases qualified. The Linux package and the release hold the bytes
they held before the replacement, so the run published nothing.

[Pull request 4](https://github.com/nucleus-os/nucleus/pull/4) changed one
test source at `e8556bd0`, and [its run](https://github.com/nucleus-os/nucleus/actions/runs/50211927687)
planned the suite's three tasks on each role. The Linux job took 1 m 51 s.
It restored the host packages and, in 26 s, the fetched files from
protected main's caches, fetched main's products for everything the change
left, assembled five trees in 33 s, compiled and linked the suite in a
root, assembled the test tree and ran the lane in its root. It published
nothing and left 79 GB free.

The [sweep](https://github.com/nucleus-os/nucleus/actions/runs/50212339491)
of `e8556bd0` rebuilt every hosted product in roots, in a checkout at
another path than any job built it in. Its eight Linux jobs reproduced
1,345 of the role's 1,346 tasks and its Mac job all 303. Both roles
fetched the releases on fresh runners and executed nothing:
`sdk.package.linux` under key `392770cb59af…` as `sha256:e2563e993f09…`,
`sdk.package.macos` under `d7a12aceb9bb…` as `sha256:85ab883a77a1…`, and
`sdk.release` under `757734b3db86…` as `sha256:9ef6d42acf08…` on each role,
the bytes the clean host and the workstation fetched. One lane failed in
both attempts, `test.UITests.linux-x86_64`, on
[a wait its tests bounded by wall-clock time](#lane-comparison), so that
sweep recorded no inventory. The [sweep](https://github.com/nucleus-os/nucleus/actions/runs/50220122092)
of `b9c1227c`, which corrects the wait, passed every job in its first
attempt: 1,346 Linux tasks and 303 macOS tasks rebuilt alike, the
releases fetched on both roles, and the
[swept inventory](#product-store-inventory) recorded.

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
| Cold build of the trial selection | Within a tenth of 9.3 s | 31.8 s and 33.6 s in the [prototype](#linux-environment-prototype). `android.project` starts Gradle from an empty home, which the baseline's 6.1 s did not. |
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
system's own services. The [prototype's jobs](#macos-confinement-prototype)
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
| The per-user temporary directory | `docc` stages every archive there. SwiftPM, the Swift driver, `dsymutil`, the linker and the compilers keep temporaries, manifests, locks and macro expansions there. | 16,995 read, 50,803 written | An action's temporary files stay in its own directory. `TMPDIR` moves Clang's and the Swift driver's. On the host Foundation answered the per-user directory under `TMPDIR`, `HOME` and `CFFIXED_USER_HOME` alike, and `docc` stages through it. Inside the [profile](#macos-confinement-prototype) Foundation follows `TMPDIR` too. |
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
| `/usr/bin/codesign`, `derq` and `xcode-select` | 92 | SwiftPM's, in the consumer check and the documentation's symbol build. The second runs inside the [profile](#macos-confinement-prototype), which everything SwiftPM starts inherits. |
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
| `UITests` | The font service, preferences and distributed notifications, the time zone, and image fixtures in the per-user temporary directory | Isolated. The suite passes inside the [profile](#macos-confinement-prototype) without the font service. |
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

### macOS confinement prototype

[Phase 2](hermetic-macos-builds-plan.md#phase-2--prototype-the-confinement)
runs a Mac action under a Seatbelt profile that Collider writes from the
action's declaration. `COLLIDER_CONFINED` selects it, and a confined task
takes a key of its own, so one host holds both paths' products. Build the
selection on each path from an empty `COLLIDER_CACHE`, then again warm:

```sh
COLLIDER_CACHE=/absolute/empty/production collider build --results production.json TASK...
COLLIDER_CONFINED=1 COLLIDER_CACHE=/absolute/empty/confined collider build --results confined.json TASK...
```

1. Repeat the confined build from a checkout at another path, with another
   empty cache and a caller's environment that sets `SDKROOT`, `TOOLCHAINS`,
   `CPATH`, `LIBRARY_PATH` and `TMPDIR`. Every key and every output digest
   of the two results must match, and so must another host's.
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
revision: 302 tasks in 480 actions. The prototype confines the recipes of
466 of them: every framework compile, link and symbol bundle, the Skia
prebuilt and its XCFramework, the documentation and 16 lanes. The other 14
stay on the host until Phase 3, with the release check: the public
surface, Vulkan generation, the CEF check, the consumer check and
`SkiaGraphiteTests`, which opens a Metal device.

On 2026-12-18 the Mac Studio ran the procedure with the prototype applied
to `90b5e438`. It runs macOS 27.3 with Xcode 27.3 at
`/Applications/Xcode.app`, Homebrew and the Command Line Tools. The cold
builds ran alone, the warm builds twice on an idle machine, and each start
300 times in three trials.

| Measure | Production path | Under the profile | [Phase 1's limit](#macos-environment-baseline) |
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
| The profile against the production path on this Mac, which holds Xcode where the prefix map names it | 537 of 647 outputs are the same bytes: the Skia prebuilt and its XCFramework, the documentation, every public check and all but two compiles. The other 110, in 108 tasks, have the three causes below. |
| A bridge source that includes `/opt/homebrew/include/assuan.h` | Clang reports `Operation not permitted`, the action fails and Collider prints `denied: file-read-metadata /opt/homebrew/include (clang)`. |
| The 16 isolated lanes | Each passes inside the profile with no Mach service. `UITests` needs no font service there. |

The outputs that differ from the production path's follow from the fixed
environment, and the cutover brings each to every macOS product.

| Cause | Outputs |
| --- | --- |
| `SDKROOT` is set. An image the Swift driver links then records the SDK's version, 27.3, in its build version, where the production path's records the deployment target, 27.0. The image's UUID and signature follow, and its symbol bundle carries the UUID. | The 103 trees the Swift driver links, of 114. The nine libraries Clang links record 27.3 on both paths. |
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
came first and built the production path beside the profile. Its confined
builds failed `sdk.docs` alone, and their other 646 digests were the Mac
Studio's. Git then ran through a link in the action's directory, could not
find itself beside the link, and read the configuration of the
`/Applications/Xcode.app` its build names, which the profile hides on a
runner and which is the role's Xcode on the Mac Studio. An action's `PATH`
now leads with Xcode's program directories, and no output changed.

| Measure on a hosted runner | Production path | Under the profile |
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

Measure checkout work separately from account and trial stores. Linux
`.nucleus/work` held only three empty slot lock files. Before checkout
reclamation the same checkout had 36.25 GB of extracted trees, 2.43 GB
of SwiftPM scratch and 25 MB of run records. Pruning the isolated trial
stores reclaimed their accounted entries under the cache locks.

Run the [tree owner test](../../collider/internal/plan/trees_test.go)
with the race detector and `-count=3`. On both roles the first reader
to close left all trees intact despite a zero budget. After a child
exited with a partial extraction the last reader removed the orphan
and the oldest tree. It retained the recent tree and unrelated data.
The [shared extraction test](../../collider/internal/plan/resolve_test.go)
ran eight concurrent consumers. Account for allocated regular file
blocks separately from directories and apparent file length.
After the first sweep the Linux checkout held 34,356,568,064 allocated
file bytes against a 34,359,738,368 byte limit. Recheck the bound
after the last active reader leaves.

After the indexed checkout trials above, sum allocated regular file
blocks once per device and inode in the owned digest directories.
Compare the independent account totals from `collider cache usage`.
Linux retained 34,349,076,480 bytes in the checkout and 34,157,027,328
in the account. The Mac retained 2,382,524,416 and 6,417,350,656 bytes.
Each was within its own 32 GiB budget. Repeating all seven packages
above with `-race -count=3` passed on both hosts, including owner
exit during extraction, simultaneous consumers and checkout lease
recovery. Only Linux has the socket filter tests.

On the `98df5852` schedule repeat those packages plus `internal/cijobs`
and `internal/cirun` with `-race -count=3`. All nine passed on both hosts,
as did the full Go suite, its uncached race run and whole-tree hygiene
on Linux. The [Linux child probes](../../collider/internal/process/socketfilter_linux_test.go)
run eight parallel starts. A separate child holds a thread with its
own filter. Require the install to report that thread and the launcher
to exit before executing the probe. A generic setup error fails the test.

After the [paired builds](../architecture/system-architecture-qualification.md#dependency-enforcement-baseline)
and the release and debug image checks, the checkout and account used
34,354,872,320 and 34,256,031,744 bytes on Linux. The Mac used
2,425,970,688 and 6,417,350,656 bytes. Both limits apply independently.
Pruning the dedicated trial caches removed all accounted entries.
Both row strides passed again in 16 ms together in release and 75 ms
in debug on Linux. Compare the full-size benchmark separately.

At `ee793eb9` the full Go and uncached race suites passed on each
host. Three race repetitions of all nine packages and of
`TestCheckoutNavigation` passed on each. After the fresh pairs the
Linux checkout and account held 34,354,872,320 and 34,348,158,976
bytes. The Mac totals were unchanged. All stayed below 32 GiB each.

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

The process test first failed on overlapping prunes: one prune's listing
met an entry another had evicted, and an emptied store kept every lock
file. One account held 44,007 lock files for 3,536 payloads. A prune now
counts such an entry as gone and removes a lock file with its entry. At
`21eac194` the uncached race suite passed on Linux and macOS with the
process test.

The trial built `test.WaylandWireTests.linux-x86_64` and `android.bindings`,
eleven tasks, from two Linux worktrees at one revision. A loop ran
`collider cache prune --budget 0` and `collider cache usage` every two
seconds for as long as a build lived. A build under the normal account
cache supplied the keys and output digests to compare. Other tracks
built throughout, so the trial records no timing.

- **First attempt.** At `4ddb09d9` one of the overlapping builds failed
  with `the local result's payload was reclaimed`. It had decided to reuse
  a result the other worktree saved, and a prune took the payload before a
  consumer staged it. A resolution now leases what it reuses until it
  closes. The same trial showed that result indexes were never reclaimed:
  one account held 64,593 of them, 260 MB. They are cache entries now.
- **Overlap.** At `21eac194` both builds passed across 28 prunes. The
  second reused six results the first saved. The prunes left 1,184,546,816
  to 1,184,571,392 allocated bytes while the builds held them and 0 after
  both ended. Each build resolved the baseline's eleven keys and nineteen
  output digests.
- **Owner interruption.** From an empty cache, one build received
  `SIGKILL` while admitting the `android.generator` tree, 35,848,192 bytes
  into its staging. The next prune removed that staging. The other build
  executed the task itself and passed across 27 prunes with the baseline's
  keys and digests. The killed worktree then built alone with the same
  result.
- **Reclamation.** After the last build the cache held 1,744,392,192
  allocated bytes in 3,031 files. A zero-budget prune left 0 bytes and no
  file: no payload, result index, staging or lock file.

Every trial command named the trial cache through `COLLIDER_CACHE`. The
account cache served the other tracks' builds meanwhile, so its totals
show nothing about the trial.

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

The [sweep](https://github.com/nucleus-os/nucleus/actions/runs/50051889826)
of `f9013694`, with nothing suspended and nothing held, fetched every
release on fresh runners. Each resolved the planned key, verified the
manifest, downloaded the output its record names and executed nothing.

| Role | Release | Key | Manifest | Output | Transfer |
| --- | --- | --- | --- | --- | --- |
| `linux-x86_64` | `sdk.package.linux` | `baa0588df797…` | `sha256:bbddd3acdb23…` | `sha256:78488a45bd9e…` | 91,050,496 bytes in 1.1 s, 88 hits |
| `macos-arm64` | `sdk.package.macos` | `820fb3a693e0…` | `sha256:e9914ef70e24…` | `sha256:87f267b0a2db…` | 22,365,184 bytes in 0.5 s, 85 hits |
| `linux-x86_64` | `sdk.release` | `82004e67a604…` | `sha256:a2652d58739c…` | `sha256:0ff5b30f845e…` | 115,231,744 bytes in 1.6 s, 177 hits |
| `macos-arm64` | `sdk.release` | `82004e67a604…` | `sha256:a2652d58739c…` | `sha256:0ff5b30f845e…` | 115,231,744 bytes in 1.6 s, 177 hits |

Both roles derived one key for `sdk.release` and received one manifest and
one file. The outputs are the packages and the release that
[`0.29.0`](#unified-promotion) and its platform tags publish.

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

[Run 50012917907](https://github.com/nucleus-os/nucleus/actions/runs/50012917907)
at `0f0b17a5` recorded the first inventories. Its plan opened on 1,652
hosted tasks with 1,619 manifests and 2,259 layers holding 5,489,318,939
bytes, and 33 tasks without a product. Read from a workstation while its
jobs ran, the attempt stood `running`. It closed `partial` with 1,650
manifests, 2,295 layers and 5,955,143,018 bytes. The two failing Linux
tests had no product, and the closed inventory named `collider (xcode-27)`
and `linux-x86_64-tests` unsuccessful. The attempt added 31 manifests, 36
layers and 465,824,079 bytes.
[Run 50010970427](https://github.com/nucleus-os/nucleus/actions/runs/50010970427),
from before the records existed, read `unrecorded`. No release qualified
in the first run: each verdict named the tests without a product, the
failed gate and every input without a reproduction record.

[Run 50014704391](https://github.com/nucleus-os/nucleus/actions/runs/50014704391)
at `dec531a8` was cancelled by the next push while the Mac built. It read
`interrupted`: an opened inventory of 1,568 manifests, 2,164 layers and
5,377,293,713 bytes with 84 tasks without a product, and no closed one.
[Run 50016215382](https://github.com/nucleus-os/nucleus/actions/runs/50016215382)
at `731e17b6`, under a `linux-x86_64` suspension, opened on 1,619
manifests, 2,260 layers and 5,572,400,956 bytes and closed `partial` with
1,648 manifests, 2,293 layers and 5,783,316,126 bytes, naming the
suspension, the macOS package's qualification and no unsuccessful job. It
added 29 manifests, 33 layers and 210,915,170 bytes. Four tasks had no
product: the two failing Linux tests, `sdk.docs` and `sdk.release`.
[Run 50030209639](https://github.com/nucleus-os/nucleus/actions/runs/50030209639)
at `ace10d72` was the first whose closed inventory has no gap. It opened on
1,646 manifests, 2,289 layers and 5,938,234,466 bytes with 6 tasks without
a product, and closed with a product for each of the 1,652 hosted tasks:
1,652 manifests, 2,297 layers and 5,954,934,582 bytes. It added 6
manifests, 8 layers and 16,700,116 bytes. It still read `partial`, naming
`reproduce-linux-x86_64` unsuccessful.

The second attempt of
[run 50036436783](https://github.com/nucleus-os/nucleus/actions/runs/50036436783)
at `f9013694` was the first to read `complete`. Its closed inventory
`sha256:9ba67009f585f2f3296a7010d75194f62187ac8f053ecfa5104fcdc79a39a66e`
names a product for each of the 1,652 hosted tasks, the qualifications of
all three releases and no unsuccessful job: 1,652 manifests, 2,297 layers
and 5,954,953,117 bytes, counted once by digest. That is the measure of
what one revision's hosted tasks held before the
[Linux environment](collider-architecture.md#linux-environment) changed
the Linux keys. A rerun plans nothing again, so the attempt has a closed
inventory and no opened one.

[Run 50052374976](https://github.com/nucleus-os/nucleus/actions/runs/50052374976)
at `1b3f264b`, under a macOS role suspension, opened with 93 tasks lacking
a product and closed with one: `sdk.release`, which the plan held. It added
92 manifests, 136 layers and 871,883,348 bytes, and its closed inventory
`sha256:a34b7dd7e7dc9b273ea37ca4860b7d8fe23dc30810ec45991405910f6bb25115`
names the suspension, the 303 suspended tasks and the one qualification.
It read `partial`. The
[run](https://github.com/nucleus-os/nucleus/actions/runs/50056053102) at
`480da913` that removed the suspension opened with that one gap and closed
`complete` as `sha256:af51f6d1bfd634cf065340fcd43ae0b854c52b8b18290686cfcfbffd7d818864`:
1,652 manifests, 2,297 layers and 5,954,960,486 bytes, having added the
one release of 115,245,365 bytes.

[Run 50125986249](https://github.com/nucleus-os/nucleus/actions/runs/50125986249)
at `97646b24` changed no key and closed on the same measure, having added
nothing. Counted once by digest and grouped by the tasks that name them,
its layers divide as follows.

| Tasks | Layers | Bytes |
| --- | --- | --- |
| Linux | 1,720 | 4,004,995,941 |
| macOS | 437 | 1,030,787,934 |
| Android | 6 | 469,813,973 |
| Neither role's alone | 19 | 334,497,664 |
| Wasm | 58 | 94,250,253 |
| Both roles | 57 | 82,012 |

The Linux, Android and Wasm layers, 4,569,060,167 bytes, bounded what the
environment's keys replaced once: a layer whose bytes do not change is
stored once under both keys.

The environment landed at `40c62af9`.
[Run 50207416117](https://github.com/nucleus-os/nucleus/actions/runs/50207416117)
at `58b7d558` closed `complete` as
`sha256:73ae327c97da2179602b78d63527b546130a9937058b767879f61c7815a616fa`
with 1,652 manifests, 2,297 layers and 5,956,203,914 bytes, so one
revision holds what it held before. Every key of both roles changed. Of
the layers, 1,015 were new to the store: 2,887,518,497 bytes. All 298
macOS tasks stored the bytes they had stored under their old keys, and so
did 339 of the others, among them both Skia prebuilts, CEF, Slang, the SDK
slice, the Linux package and the release.

The [sweep](https://github.com/nucleus-os/nucleus/actions/runs/50220122092)
of `b9c1227c` recorded the first swept inventory, as
`sha256:660bf8a768f81858e80f22525273e1810f359024766fbfd6bea0ae7f85487fdb`:
1,652 manifests, 2,297 layers and 5,956,754,504 bytes, every task
selected and none suspended or blocked. `collider ci inventory` reads the
attempt as `swept`. It is the latest passing sweep the retention rules
root.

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

Reading fourteen days of `main` on 2026-12-17 listed 693 runs. 197 passed
in their only attempt and 105 ended with no failed job. The reading took
the failed jobs' records of 95 more, 37 records from 108 attempts, and
left the 296 oldest unread once the branch's runs had made their 500 of
its 600 requests. It reported 4 lanes that failed and passed under one key
and 13 that failed with no pass, for each of which the store held nothing.
Of 229 failed jobs without evidence, 152 had listed records holding none
of their attempt, all from runs older than the record's current form, 76
had none listed and one archive weighed 84 MiB. Asked about eight runs at
once, the reading took 1m56s from a workstation. Asked about one run at a
time it took 5m29s for 2.5 seconds of processor time: GitHub answers each
job listing in one to three seconds.

The [sweep](https://github.com/nucleus-os/nucleus/actions/runs/50128468096)
of `97646b24` ran the `lanes` job with the hosted token while
`reproduce-linux-x86_64-tests` failed, and the job succeeded in 2m15s. Its
`lane-comparison` record covers the same fourteen days: 695 runs, 198
passed in their only attempt, 105 with no failed job, 95 read and 297 left
unread at 515 of 600 requests. It holds 38 records from 108 attempts, the
same 4 matched lanes and 13 unmatched ones, and 222 failed jobs without
evidence: 147 whose listed records hold none of their attempt, 74 with
none listed and the 84 MiB archive.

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
- **[Reproduction beside the build](#availability-scheduling).** No
  protected run has yet rebuilt a release input since the reproduction
  jobs began starting with the product jobs. Read the first that does:
  each reproduction job's start, its `await` spans and its end against
  its role's last publication.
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
- **A version promoted without its public rebuild.** No protected run has
  promoted a version since `sdk-consumer` was removed. The first that
  does shows the first row of [unified promotion](#unified-promotion): the
  macOS candidate running the preceding version's executables beside a
  candidate that differs from it, and `sdk-publication` resolving the
  version before it records. Record the elapsed time from `sdk-bundle` to
  the recorded promotion beside
  [run 50257754500](https://github.com/nucleus-os/nucleus/actions/runs/50257754500),
  which took 11 minutes 10 seconds from `sdk-bundle` to its last consumer,
  4 minutes 3 seconds of them after the promotion. Three failure rows stay
  open after that, and only a run shows them: executables that fail beside
  the candidate, a version that does not resolve, and a job that stops
  between the promotion and the publication.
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
