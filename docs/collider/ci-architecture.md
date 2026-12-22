# CI architecture

## Invariant

Every CI job runs on a GitHub-hosted runner. No machine the project owns runs
an Actions runner, holds a builder account, or keeps state a CI job depends
on. Each job starts from an empty runner and carries warm state only as
products fetched by key from the attested product store, and as the Actions
cache entries that save compile time without ever deciding whether a task is
current. [Collider's architecture](collider-architecture.md) defines keys,
the store, and execution.

[Hosted availability](#hosted-availability) defines how a reviewed policy
suspends hosted work, what a run then schedules, holds and reports as
outstanding, and how the checks return.
[Release qualification](#release-qualification) and the
[publication contract](../distribution/swift-sdk-distribution.md#publication-contract)
define how each platform's SDK qualifies and publishes on its own and how
one version is promoted from them.

## Build roles

- **macOS arm64** runs on the standard `xcode-27` runner with the Xcode
  `collider/roles.json` declares: the macOS core tests, the XCFramework, the
  SDK's macOS slice, and the symbols its documentation is rendered from.
  Suites that need an Apple GPU family run on a developer's Mac with
  `collider test 'apple-gpu.*'`.
  Separate lanes cover the GPU device, renderer and viewport exchange.
  Hosted runners check device unavailability when Metal 4 is absent.
- **Linux x86_64** runs on the standard `ubuntu-26.04` runner: every Linux
  and Android task, offline in a root of the [Linux environment's](collider-architecture.md#linux-environment)
  pinned trees. The runner's own compilers, SDKs, Java and Android NDK are
  outside every root. The `gpu-loader` lane and the pinned libwayland lanes
  run there, against the test tree. Nucleus never renders on a software
  driver, so every lane that draws needs a GPU: `gpu-headless` needs a GPU
  render node, and the `gpu-drm` and `session-kms` lanes also the test seat
  `collider setup --install` adds. They run by hand.

The [Linux role workflow](../../.github/workflows/linux-role.yml) prepares
the role once the plan leaves it running, as two caches a job
[restores](../../.github/actions/linux-role/action.yml).

- **The fetched files** are every file the environment's trees are
  assembled from, under the key of `linux-environment.lock.json`, whose
  pins cover the packages, the upstream archives and the Maven artifacts.
  On a miss the preparation runs `collider environment verify`: it fetches
  each file from its origin, assembles every tree once and requires the
  digest the lock declares, so a pin an origin no longer serves fails here
  and not in a build. A job assembles the trees its tasks read from the
  restored files, each used only under the digest that pins it, and the
  account drops a tree's files once it holds the tree. A job that finds no
  entry fetches what it reads from the origins. A job that only derives
  keys and fetches products restores none. Nothing else retains the files:
  a pin set assembles while its origins serve its pins, and restoring an
  earlier one is a revert of the declaration and the lock, by the
  [update procedure](collider-build-qualification.md#linux-environment-updates).
- **The host's packages** are bubblewrap and the packages the role declares
  for what it starts on the host itself, under the key of the hosted image
  version, architecture, role declarations and installation recipe. On a
  miss the preparation resolves the Ubuntu dependency set once, records its
  archive digests and proves installation offline before saving. During
  hosted rollouts a runner may differ from the preparation job; on a miss it
  runs the same preparation and saves under its own key. A job checks the
  image and the entire archive set before activating them with downloads
  disabled. The installer uses the hosted image's Ubuntu sources for index
  updates, candidate checks and installation, and supplies the signed
  Ubuntu archive for the runner's release when the image lacks that file.
  Unrelated repositories on the runner do not participate. A failed index
  fetch or missing candidate blocks installation.

Keep dpkg triggers, the user systemd manager and bubblewrap on the host.
Each build still checks the host's capabilities and its planned keys.
Neither cache contains a checkout, built products or credentials, and no
cache holds an assembled tree: a restored tree would be bytes no digest
checked.

Tasks without a role run in the job of their first need with an available
role, or in the Linux role's main job. A task's key names its toolchains by their
declared versions, never by where it ran, so the same revision has the same
keys on every runner and developer machine of a role.

### Runner capability evidence

Probe 47915667190 on the standard labels found an Apple Paravirtual
device without Apple GPU family 7, 8 or 9. Linux could load vkms and
run bubblewrap but lacked the render node for physical DRM tests. Repeat
the probes before moving hardware work to a different runner. Use
[hardware qualification](hosted-ci-plan.md) for the outstanding records.

Have each macOS runner select the [declared Xcode](../../.github/actions/select-xcode/action.yml)
before Collider tests, product builds and SDK consumers, and verify both
its version and its build number. No build action reads the selection,
because the [confinement](collider-architecture.md#macos-confinement)
finds the declared Xcode among the runner's applications. The SDK consumer
check does, through stock SwiftPM.
Reconsider supplying a separate toolchain only if image availability
blocks a required compiler.
Account for distribution permissions, contributor access, transfer cost,
storage, integrity verification and compatibility with the runner OS.

## Events and trust

The manually dispatched [CLI delivery workflow](../../.github/workflows/cli-candidate.yml)
builds the [standalone CLI](../distribution/nucleus-command-line-tool-plan.md#standalone-cli-distribution)
on main. Its job signs a GitHub build provenance attestation over the
executables and their manifest, checks the detached bundle and stages a
workflow artifact. The build job has no product store or release write
permission. A separate job in the `nucleus-sdk` environment uses the same
publisher App as SDK delivery. Each job requests a token for its destination
alone. CLI previews and unchanged inputs request read access only.
The CLI publisher checks provenance, target identities and SHA-256 digests
before uploading to a draft, checks the draft and reads back the public
bytes. A pinned workflow from the CLI repository checks the expected
public installation on all three hosts. Neither SDK delivery nor a push
publishes CLI releases.

`.github/workflows/ci.yml` runs for pushes to `main` and for pull requests.
A Markdown-only change starts no run. Each branch or pull request has one
concurrency group, and a new push cancels the run in flight.

A run is protected when it is a push to `refs/heads/main` of
`nucleus-os/nucleus` running `ci.yml` from that ref. `plan` decides that
once and every job that publishes or records asks it. Only a protected
run's `plan`, product, reproduction and `qualify` jobs get a token that
writes the product store and an OIDC token that signs proofs; the proof
binds each product and record to that workflow and ref, and every reader
verifies it. The jobs stay in `ci.yml` itself: a reusable workflow signs
under its own identity, which no reader accepts.

A [delivery](#delivery) is `deliver.yml` dispatched on the same ref. Its
job that reads a version back signs under that workflow's identity, and
readers accept it for a promotion alone.
It grants no product and no qualification, so a delivery can only hand on
what verification recorded. `ci.yml` signed promotions
before deliveries had a workflow of their own, and they stay valid. The
publisher job holds the SDK repository's credential and no store or
signing credential. The one job that may write to this repository tags the
released revision and runs no code of it. No job starts a workflow.

The sweep signs only its [swept inventory](#release-qualification), under
its own workflow's identity on the same ref, which no product, reproduction
or qualification accepts. Jobs persist no checkout credentials and receive
no other secret. Collider [takes each token](collider-architecture.md#execution)
out of its environment as it starts, so a job's tokens reach Collider and
no action, lane or tool it runs. A pull request reads the product store
anonymously. Its
jobs exchange the products it changes, and its failures,
through the run's artifacts, which never reach the store.

A protected product published before cancellation remains available to
later runs by verified key. A successor can start the same unfinished work
again. Keep [revision isolation](collider-build-qualification.md#revision-isolation)
for unfinished work. Cancellation stops the producer with its revision.
Attempt artifacts grant no right to publish. Every revision resolves
its own graph and owns its checks and outcome. A product hit cannot
authorize a release or certify a revision.

Sharing unfinished work requires a producer that survives cancellation
under the same protected identity. Require an atomic, renewable claim
scoped to the trust domain, role and full key, with expiry and fencing
against stale owners. Bound subscribers and abandoned work. Recover
after owner loss and missed notifications by checking the store again.
Verify content and proof independently before reuse. Conflicting
results for one key fail reproduction. Preserve attempt-local exchange
for pull requests.

## Jobs

GitHub Actions schedules work across machines and Collider schedules it
within one. The product jobs name no task: `plan` gives each its
selection. A job that cannot produce a task it names records the failure
for the run's attempt, on the store in a protected run and among the
run's artifacts in a pull request, and the jobs awaiting that task stop
with its reason. A job that ends without recording one, as when GitHub
never gives it a runner, stops them too: they watch the job the plan names
for the task. A retried attempt waits afresh.

Each role's work is a chain of jobs of its own: its Collider check, its
product jobs and its reproduction. A job waits only for jobs of its own
chain and for the shared gates. `qualify` follows every chain and judges
the release for every platform once.

- Collider checks run the Go suite and check the launcher on each selected
  role. Linux and macOS enable the race detector. Windows gives the C
  compiler to isolated build actions only. Its job reports the five
  slowest tests in each of `catalog`, `framework` and `winroot` from the
  same Go test event stream. Package runs overlap and subtest times are
  included in their parents. Each job reports its runner against its role.
  A test acquires nothing and skips
  without the tree it reads, as on a host that has built nothing yet, so
  the Linux job first assembles the role's trees with
  `collider environment provision`. No test assembles one: under the race
  detector unpacking the toolchain alone outlasts a test's bound. The Linux
  job reports the disk it leaves free. Reuse compiled packages.
  Force a fresh test run with `-count=1` because Git reads checkout
  inputs and the compiler and editor run outside the Go test process.
- `linux-role` supplies the prepared role to CI and reproduction.
  It has read-only repository access and needs no signing identity.
- `hygiene` runs `tools/check-hygiene.sh` over the whole tree on the Linux
  role with `collider toolchain swift-format`, the pinned Swift tree's, so
  it formats as every developer's does.
  The licenses section checks pinned components, vendored files and
  Skia archive coverage against the [inventory](../../third-party/inventory.json).
  The docs section checks local inline links and headings, domain paths,
  unique names, index coverage and opening plan statuses. The pre-push
  hook also checks these on Markdown-only changes.
- `plan` runs `collider ci jobs`: it derives every key without building,
  applies the [hosted availability](#hosted-availability) policy and
  assigns each unresolved task the selection reads to one job by role and
  build group.
  Every job resolves its selected tasks and verifies their prerequisites.
  Unrelated hits in the same group need no further lookups. Each role's
  jobs are a matrix of their own, and an empty one skips that role's
  product jobs. The plan also names the roles whose own
  checks run and the releases it holds, and every other job follows it. A
  plan that fails names no roles, and the Collider checks and `hygiene`
  then run for every role. Plan against declared toolchains even
  on a runner missing those tools. Pass the key map as gzip JSON encoded in
  base64 to fit the role job's environment. Each job decodes it before
  checking its own keys. The job keeps the whole plan as the run's
  `hosted-plan` artifact. A protected plan records itself in the store as
  the attempt's opened [inventory](#release-qualification) before any other
  job starts, and fails when it cannot.
- The product jobs are those matrices, named as the plan names them. Each
  starts at once, executes its own tasks, and awaits every other job's
  products: on the store in a protected run, through the run's artifacts in
  a pull request. Each must derive the keys `plan` derived, so roles that
  disagree on a task's inputs fail at that task with both keys. A protected
  job publishes what it executes.
- `reproduce-linux-x86_64` and `reproduce-macos-arm64` gate what protected
  main releases. The catalog declares what is released: each platform's
  package. `plan` names the roles
  with something to repeat: what the run builds of what those
  read, and what it reuses while the store holds no
  [reproduction record](collider-architecture.md#product-store) of that
  product. The plan names each role's share as the job's tasks, and the job
  starts beside the role's product jobs, not after them: on the macOS role
  the build and its repetition are the longest two steps of a release, and
  in sequence they set the run's length. A fresh runner checks the revision
  out a second time in another directory and executes those tasks there. A
  task whose product the store already holds is compared at once. A task
  whose product a job of the run is still building executes as soon as its
  own inputs have been compared, waits for that job to publish the product,
  and then requires every output digest to match it. The job therefore
  trails each product by the time it takes to publish, not by the build.
  It takes every other product from the store, publishes no product, and
  records each match in the store, signed with the job's identity. It must
  derive the keys `plan` derived, as a product job must. When the job that
  builds a task fails, the repetition of that task stops with its reason;
  when none publishes it within the job's wait, it stops saying so. A
  product that carries the clock, the checkout's location or the order of
  its build fails here, before a release contains it. A run that publishes
  a product and stops before repeating it leaves no record, so a later run
  repeats it even when every task is a hit. The job repeats the role's
  whole share whatever becomes of the role's tests: a release whose check
  fails is not published, and what was repeated of it stays recorded for
  the run that passes. A role whose releases read only recorded products
  has no reproduction job. A release that reads a task needing hardware,
  a measurement among them, fails the plan: what ships follows its key
  all the way down.
- `qualify` runs `collider ci qualify` on protected main once every job
  above has ended, however it ended. It judges each release alone against
  its [closed requirements](#release-qualification), records each release
  that meets them and has no record yet as qualified at this revision, and
  records the attempt's closed inventory. Its verdicts are the
  `hosted-qualification` artifact and the job's summary. It records and
  does not judge the run.
- `outcome` records the attempt once every other job has ended: what the
  plan left out and how each job ended, as the `hosted-outcome` artifact
  and the job's summary. It records and does not judge.

Keep macOS product builds and tests on one Xcode runner. Split a role
into more jobs only where independent work saves more elapsed time than
the added setup and product transfers cost, and keep portable work off
the Mac runner where its inputs and consumers allow. A test-only
miss still selects just the outstanding work. The independent Collider
check and published SDK consumer check retain their own environments.
Windows builds and checks its SDK in a separate job from the release tests.
Each performs a whole-module compile of NucleusUI. Concurrent SDK and
release compiles on one hosted Windows runner were still running after
more than eleven minutes, while a previous release compile finished in
about two minutes. Separate runners keep their compiler resource use independent.
The [build role placement plan](ci-build-role-placement-plan.md) tracks
portable work and measures how Mac provisioning affects independent jobs.

Assemble the development runtime in the job building its framework
trees. The runtime inherits the configuration's group. A runtime-only
miss still selects just that task and resolves its prerequisites.
Keep the separate Tracy receiver build independent of assembly. The
[placement checks](collider-build-qualification.md#runtime-assembly)
cover cold and assembly-only selections.

No hosted job measures. A hosted runner shares its processor, and two of
its runs of one benchmark program differ by more than the changes a
measurement is taken to judge, so a hosted timing decides nothing and a
job that takes one spends a runner on it. Every measurement lane names
the hardware it needs, a machine that runs nothing else while it
measures, and the plan leaves it out as it leaves out every lane that
needs hardware. A machine that meets the requirement
[measures](../graphics/render-benchmarking.md), and Collider runs each
measurement [alone](collider-architecture.md#execution) among the
command's actions. Hosted
jobs still build the benchmark programs, so that machine fetches them.
The counts of work that hold on any machine are tests in the suites of the
modules that do the work.

### Delivery

A push to `main` qualifies the SDK and releases nothing. Someone decides
when what qualified becomes a version, and starts
`.github/workflows/deliver.yml`:

```sh
gh workflow run deliver.yml --ref main
```

A version therefore gathers the commits since the one before it, and a
fix reaches applications when someone releases it. The command names no
number: the delivery [finds it](../distribution/swift-sdk-distribution.md#publication-contract).
No tag starts a release, because a tag would stand before the release had
passed. Only `main` is released. To try a branch in an application, replace
the package with a local export through `swift package edit`.

A delivery holds no state. `collider ci undelivered` walks back from the
tip of `main` to the newest revision that qualified every platform's
package and reads from the signed records whether the newest version
exposes those packages. A delivery that failed or
stopped is therefore completed by starting another, and one that finds
nothing missing ends there. An older revision is never delivered once a
newer one qualified. The run's summary names a newer revision that lacks
some platforms and how each stands there.

A platform that had no machine need not hold back the others:

```sh
gh workflow run deliver.yml --ref main -f without=macos -f reason="GitHub had no Mac"
```

The version then carries every other platform of the newest revision that
qualified them, and its release record names the platform and the reason.
Leaving one out is always this explicit, and only for a platform every
attempt left `untested`. A delivery refuses to leave out one that qualified,
one whose checks failed in any attempt, one the records say nothing of, and
Linux. When the platform qualifies later, the next delivery publishes a
version that adds it, from the same revision or a newer one.

Deliveries take turns in one concurrency group, and no push cancels one.
One runs to its end, and
GitHub keeps only the newest of those that wait, so the next delivery goes
straight to the newest qualified revision. Turns and that choice together
keep a version from going back to an earlier tree. The publisher therefore
refuses a rerun of its run, whose selection may be older than what has been
delivered since: retry with the same command.

- `select` runs `collider ci undelivered`. It plans nothing and builds
  nothing. Every later job is skipped when the newest version exposes the
  packages.
- `assemble` runs `collider ci assemble` at the selected revision. It takes
  each platform's package from the store, requiring the key and the digest
  its qualification names, renders their documentation and joins them into
  `sdk.release`. It builds nothing of a platform.
- `candidate (RUNNER)` resolves the joined package
  in a fresh external application on each carried platform's role before
  anything of the
  [version](../distribution/swift-sdk-distribution.md#publication-contract)
  is public. The release's package stands in
  for the public repository through a SwiftPM mirror, and each binary is the
  release's own, placed where SwiftPM keeps what it downloaded and checked
  against the manifest. The application builds and runs.
  A failure on any role publishes no version. This is the version's only build. The Linux
  candidate also runs `collider ci changes`, which compares the release's
  interfaces for each platform with those of the newest public version that carries it and
  lists the commits since it.
- `publish-sdk` waits for every candidate and advances the version from the
  archive `assemble` named by its digest: the
  minor when the comparison found a break and the patch when it found none.
  The version's one GitHub release carries every platform's downloads, with
  the comparison as its notes. A
  tree the latest version already exposes publishes none and is reconciled
  with that version. Only this job holds the SDK repository's credential. It
  holds no store credential and runs no build.
- `sdk-publication` reads the public version back on one Linux runner. A
  fresh external application selects the version from the public URL,
  which downloads the binaries its manifest names for Linux, and must pin
  the publisher's commit. For Android it also installs the public ZIP
  using the descriptor from that commit. The job then records the
  [promotion](#release-qualification) in the store, which completes the
  release.
- `tag` puts `sdk-VERSION` on the revision in this repository once all of
  that has passed, so a tag always names a version that shipped. It may be
  rerun alone.

The steps that need one machine and one credential share a job, and no
others do. The publisher's credential stays out of every job that runs built
code. A delivery's jobs
check out the revision they deliver, while the workflow itself comes from the
tip of `main`.

The version tag starts the public samples in the SDK repository, through the
workflow the package carries. Their builds never delay a delivery or require
publisher credentials. The
[publication contract](../distribution/swift-sdk-distribution.md#publication-contract)
owns retry and version semantics. Pull requests have no publication path.

### Hosted availability

The targets Nucleus supports, the machine that executes a task and the
hosted work available today are three separate facts. A hosted outage
changes only the last: it limits what a run verifies and leaves supported
targets, local builds, hardware lanes, toolchain validation and every
product key as they were.

Every catalog task declares its [scope](../../collider/internal/catalog/scopes.go):
the targets it verifies or delivers, or shared when it serves every target
alike, as a source generator does. Its role still names the machine that
executes it. The Linux role hosts `linux-x86_64`, `android-arm64` and
`wasm32-unknown-wasip1`. The macOS role hosts `macos-arm64`. A task for
several targets needs each of them. Build
groups only partition jobs.

[`collider/hosted-availability.json`](../../collider/hosted-availability.json)
alone suspends hosted work. Each entry names a target or a runner role, an
owner, a reason and the observable condition for resuming. An empty list
enables every hosted check. `collider ci jobs` reads the policy before it
plans and refuses one it cannot act on exactly: an unknown field, target or
role, an entry naming both or neither, a missing owner, reason or
condition, a repeated entry, or a target whose role is already suspended.
A failed job never changes the policy. Only a reviewed change to the file
does, and the [check selection](#check-selection-trial) requires every
check for it.

`plan` validates the whole graph before any suspension applies, so a cycle
or a hosted task that needs hardware behind a suspension still fails the
plan. It then decides each hosted task on its own:

- **Selected.** The run verifies it, from the store or by producing it.
- **Suspended.** The policy suspends its role or one of its targets. A
  suspended role suspends the targets it hosts. The task stays outstanding
  however warm the store is: a stored product was verified for its key and
  is not this run's check of the target.
- **Blocked.** It reads a product the store lacks and no available role
  produces. The report names the path to that producer and the reason.

The jobs hold the misses in the union of the selected tasks' closures, each
assigned once. A suspended target's task leaves the run unless a selected
task of another scope reads it. Then the run produces it as that task's
input: with `linux-x86_64` suspended, the Wasm tests still build the Linux
frameworks they read. A stored product serves whoever reads it,
whatever is suspended, because every reader verifies its proof by key. A
portable task moves to an available role. The reproduction jobs cover only
releases the run selects, and a sweep repeats only selected products.

The plan prints the coverage: the suspensions, the count of selected tasks
and every suspended or blocked task with its reason. `collider ci jobs`
carries it as `coverage` in its JSON, and the planning step writes it to the
job summary, with a warning on the run, when anything is outstanding.

Pushes, pull requests, the sweep and the probe run under that one plan, and
every job follows it:

- **Role checks.** A runner role is the hosted runner with the role's
  declared toolchain. The Linux role's preparation, `hygiene` and the
  Collider check on each role run while the role is available, whatever
  the policy says of a target the role hosts: with `linux-x86_64`
  suspended, Ubuntu still prepares the role, checks hygiene, tests Collider
  and runs Android, Wasm and the shared checks. Planning needs only the
  Ubuntu runner. A suspended role runs none of its checks, and its
  preparation is skipped rather than failed.
- **Producers.** A job awaits only products the store holds or a job of the
  run produces. The registry budget and each job's waits cover the selected
  jobs alone, so none waits on a producer the policy removed.
- **Releases.** The plan holds a release while the run leaves out anything
  the release [requires](#release-qualification), which is every platform's
  target.
- **Failures.** A suspension is no failure and a failure is no suspension.
  An enabled check that fails fails the run whatever else is suspended.
- **Recovery.** Removing an entry restores normal scheduling at the next
  run. Every task it suspended is selected again: a miss is produced and a
  hit is this run's check once more. What the release reads and the store
  holds without a reproduction record is repeated then, even when nothing
  is built.

The `outcome` job joins the plan's coverage with how each job of the
attempt ended. An attempt is complete only when its plan left nothing out,
held nothing, and every job succeeded or had nothing to do. It lists a job
that failed apart from one no machine ever took. The record is
per attempt. The [check selection](#check-selection-trial) reads a role's
checks from the jobs themselves: a run that left a role out has no
Collider job for it and is no baseline for that selection.

A suspended role is only looked at. The [probe workflow](../../.github/workflows/probe.yml)
runs daily and on dispatch, apart from every verification run, so a role
whose runners cannot be had holds no run waiting. For each suspended role
a runner prepares the role's declared toolchain as a job of the role would
and reports whether it could. On the macOS role that selects the declared
Xcode by version and build. The probe decides nothing: only removing the
entry resumes the role.

### Release qualification

A release is qualified on evidence for exactly what it requires.
The releases are the packages of the platforms in the catalog's
[platform list](../../collider/internal/catalog/platforms.go).
Each qualifies on its own checks and with its own
signed record, whatever becomes of another platform. A later attempt at the
revision adds the records of the platforms it completes and moves none that
stands. No hosted job of a push reads two platforms' packages, so none waits
for another platform's machine.
A [delivery](#delivery) selects the newest revision qualified for every
platform, less those it is told to leave out, and joins their packages. The
candidate jobs run once per host. Linux also installs what the Nucleus CLI
downloads: it installs the Android ZIP and builds Counter for Web against
the candidate SwiftPM pin. It verifies each public download against the
descriptor of the resolved release before `ci published` records the
package.

A platform's package is everything its version needs of that platform, and
its [record](../../collider/internal/release/task.go) names the platform of
each download. They are build products, and none is published by itself.
SwiftPM or the CLI installs a platform:

- `sdk.package.linux`, `sdk.package.macos` and `sdk.package.windows` are
  SwiftPM's. Each native role builds and tests its own slice, and the
  package holds that slice, a manifest that names only that platform, the
  usage instructions and the SDK skill. Each passes that target's
  `sdk.release-check` and staged `sdk.consumer`.
- `sdk.package.android` and `sdk.package.web` are the CLI's. Each is one
  [download and its descriptor](../../collider/internal/release/download.go),
  which binds the download to the commit SwiftPM selects. It has no
  manifest. The job that builds the download also makes the package.

A delivery's `sdk.release` reads those packages and the documentation, and
nothing else of the SDK. `sdk.docs` renders that from the symbols in the
same packages. It joins each package's manifest section into one manifest,
takes the union of their trees and keeps every binary as the package holds
it. The assembly fails when neither a package's manifest nor a descriptor
declares a download its record names, when a manifest downloads from
anywhere but the version's own release, when an asset
differs from its recorded checksum, when two
packages disagree on a shared file or declare the same platform, when a
package is for a platform the release leaves out, or when
the documentation is absent. The version therefore carries exactly the
bytes each role tested, and its promotion names each package's digest
and qualification. A failure of the join or of the documentation shows when
a delivery starts, before anything is public, and not in the push's run.
Changing one platform's packaging leaves the other
platforms' packages reusable.

`collider ci jobs` gives each release the closed list of what it requires,
which follows from its targets:

- **Gates** are the jobs that check the revision itself: `plan`, `hygiene`
  and the Collider check on the Linux role, where planning and hygiene run,
  and the Collider check on each role that hosts one of the release's
  targets.
- **Checks** are every hosted task whose targets are all among the
  release's, every shared task, and everything the release reads. A task
  for several targets needs each of them.
- **Inputs** are the release and what it reads. Each needs a
  [reproduction record](collider-architecture.md#product-store).

The plan holds a release when the run does not select it, when a gate's
role is suspended, or when a check is outstanding. A check for one of the
release's own targets is outstanding whenever the run leaves it out. A
shared check, or an input for another target, is outstanding only when the
store lacks its product and the run does not produce it: a product
protected main published under the key this revision derives was verified
for exactly these inputs, whichever role has since been suspended. A
suspension of a platform's target or its role holds that platform's package.

A release qualifies when every gate succeeded in this attempt, the store
holds a product under this revision's key for every check, and it holds a
reproduction record for every input. A failed, cancelled or suspended job
leaves its tasks without products and blocks only the releases that require
them. The verdict names every requirement that lacks evidence, and how the
attempt leaves the release:

- **qualified**: nothing is missing.
- **untested**: everything missing was the work of jobs no machine ever
  took, as when GitHub has none to give. GitHub calls such a job cancelled
  or failed. It has no runner and no steps, and it shows nothing against
  the release. A task that could not be tried because it reads such a job's
  product counts the same.
- **failed**: a job that ran left something without evidence, whatever else
  had no machine.
- **held**: the plan left some of it out of the run.

`qualify` judges every release once the attempt's checks, products and
reproductions have ended. The first qualification of a release at a
revision stands: a rerun's judgement records nothing over it, so what a
publication names never moves under it.

A qualification is a signed record in the store, by release and revision.
It ties the revision to each input's key, product, output digests and
reproduction record, to each other check's key and product, and to the gate
jobs of the attempt. Evidence for a key is shared: two releases, or two
revisions, that derive the same key name the same product and reproduction.
The gates belong to the revision and are never borrowed, so a store full of
hits qualifies nothing on its own. Only a protected run writes the record
and every reader accepts only protected main's proof of it: a pull
request's evidence qualifies nothing. `collider ci qualified RELEASE REVISION`
reads and verifies one, and fails when the store holds none.

The packages qualified at one revision become
[one version](../distribution/swift-sdk-distribution.md#publication-contract).
One more signed record, its **promotion**, binds the public version to
what the store retains. `collider ci published` writes it only after
reading the version back from the public repository. It is named by the
version alone and holds the version, the commit it resolves to, the digest
of the joined release, each platform's package with its digest and
qualification, and the platforms left out with the reason. It exists once: a
version found at another commit than its promotion names fails. It is the
root a version is followed from, to the source revision, the qualifications
and every product and reproduction those name. A delivery compares the
newest version's promotion with the packages it selects, so a later revision
that qualifies the same ones publishes nothing.

`collider ci versions` lists every public version with its commit and the
promotion recorded behind it, and fails when a promotion names another
commit. Versions published before promotions were recorded have none.

The store also records what each attempt kept. An inventory lists every
hosted task with its key, the manifest and layers the store held for it and
what it reads, or why the store held nothing: missing, unproven as an
interrupted publication leaves, or underived because a task it reads has no
product. It counts each manifest and layer once by digest. `plan` records
the opened inventory before any job publishes. `qualify` records the closed
one with how the attempt left each release, its qualifications, its
unsuccessful jobs and those that had no machine. A sweep of
protected main whose jobs all succeeded records the swept one. An attempt
with an opened inventory and no closed one is still running or, once its
jobs have all ended, was interrupted, and what it published is found under
the keys its plan lists. `collider ci inventory`
reads an attempt's inventories, says how the attempt stands and measures
what it added. The records sit outside product identity: no key reads one,
and a record of retained bytes grants no authority to reuse or release.
Deletion stays with the [collection plan](product-store-collection-plan.md).

The sweep fetches each release on every role that hosts one of its targets,
unless the plan holds it.

### Check selection trial

The planning job also compares the complete checked-out tree with a
successful protected push. The planning step receives its job token
for read-only Actions and contents queries to this repository. Require
completed, successful hygiene and role jobs at the protected revision.
Check the full verification step in each job. A successful job with a
skipped step or only a subset supplies no coverage, and neither does a run
that left a suspended role's job out. Compare paths,
modes and Git objects, so
deletions, renames, cancelled revisions and a changed merge base count.
The [coverage reader](../../collider/internal/cirun/coverage.go) ignores
only changes between two pure Linguist attribute lists. Failures to
identify a complete baseline require the full set. The
[check selection report](../../collider/internal/cijobs/checks.go) runs
alongside product planning and reports the baseline and reason for each
decision. It cannot omit work. Both roles run full checks, including
launcher and setup, and hygiene checks every section. [Contributor CI](contributor-ci-plan.md#select-collider-and-hygiene-checks-by-input)
owns qualification of any future omissions.

### Registry scheduling

Protected publishers overlap [local work](collider-architecture.md#execution)
with uploads. A task stages missing content by digest,
checking the bytes against the digests released locally. It waits for all
prerequisites to settle successfully before signing the result and
publishing the proof and outputs together under the task tag. A failed or
cancelled run can leave untagged blobs. These grant no authority to reuse
a task. Other jobs still require a verified product. A job succeeds only
after every required publication succeeds.

The planner marks each assigned task in another scheduled job's
dependency closure at both ends of the handoff. The producer prioritizes
its actions and registry requests. The consumer prioritizes requests
for those inputs, including verification and prefetch. Existing hits
without a scheduled producer keep ordinary priority.
A protected consumer starts transferring each verified
`tree` directly needed by a scheduled local task while other prerequisites
settle. Demand reads join the same transfer and can retry failed
prefetches. Verification, failure propagation and final publication
still follow the dependency graph.

Fetch a [signed result](collider-architecture.md#product-store) in one
request. Verify its key, output descriptors and provenance before reuse.
Download individual blobs only for consumers that need the bytes.

The planner divides 1,800 registry requests per minute among active
publisher jobs. Reserve 30 per job for polling and retries. Weight the
rest by six starts per assigned task and three per distinct existing
prerequisite in its dependency closure. Count twelve per distinct input
another job must still publish, including polls and failure checks.
These estimates cover signed results and blob traffic. Recalibrate from the
[trace](ci-diagnostic-artifacts-contract.md#reports) on broad runs.

Protected publishers read the job list of their own run and attempt once
per minute. After a successful job has been complete for a full registry
window, redistribute its share in proportion to the remaining original
allocations. Preserve the previous grant interval and never accumulate
credit. A slower observer computes a smaller share until it observes
the same completions. Missing, ambiguous or incomplete observations
release no new capacity. Failed jobs and cancellations retain their shares
except when GitHub reports a completed cancellation with explicit runner
ID zero and an empty step list. Apply the full window to that case too.
Queued jobs retain their shares because they can still start.
Keep the read credential scoped to this repository's GitHub API.

The budget leaves headroom under the observed 2,000 per minute. Each publisher
paces attempts below the retry transport, including transfers, lookups
and proof requests. There is no burst credit after idle time. Apply the
[ready work priority](collider-architecture.md#execution) to queued starts
so a producer can deliver its proof ahead of unrelated leaves. Reserve
at least every other start for the oldest request to bound the delay
for [repeated verification requests](collider-build-qualification.md#hosted-publication-burst).
Release the slot before the network transfer. Anonymous readers and the run's own
artifacts remain separate.

The Reproduce workflow (`reproduce.yml`) is the sweep. Every week, and
when dispatched, it repeats every hosted product the store holds at the
revision, not only what one push built: a product is otherwise compared
once, by the run that first built it, and reused from then on. Its plan
is `collider ci jobs`, which divides the stored products among the jobs
that build them and names in the summary each task it leaves out for
lack of a stored product. A [measurement](collider-architecture.md#execution)
follows no key and a task that needs hardware has no hosted runner, so
the sweep repeats neither. Each job builds in a second checkout in
another directory, like a reproduction job, and takes every input from
the store. A task that does not reproduce fails alone: the job keeps
both copies of each differing output under `differences/` in its run
records, names the archive entries they disagree on, and rebuilds that
task's consumers from the stored product. One sweep therefore names
every task whose output does not follow its key, and each failure
belongs to the task that reports it. The sweep reads the store and
records nothing in it.

The sweep also retrieves each candidate release as a consumer of the store
does. A fresh runner of each available role, with no product cache,
derives the plan's keys, fetches each eligible candidate in fetch-only mode against
them and executes nothing. A release the store lacks, a key that differs
from the plan's, a proof that does not verify and a download that differs
from the stored digest each fail the job. The summary names the roles that
sweep, the suspended roles, and each release as a candidate or as held with
its reason, apart from the tasks the store holds no product for.

A [delivery](#delivery) can run beside a later push's publishers and takes no
share of their budget. It writes two small records for a version, which the
headroom holds.

## Sanitizer lanes

The address, undefined-behavior, and thread sanitizers run on the Linux role
as three hosted jobs, one per sanitizer configuration, beside the test job.
Each configuration links only frameworks built with its sanitizer, against
the runtimes of the exact compiler that instrumented them: the Linux role's
pinned toolchain's compiler-rt, never runtimes from another toolchain. A
lane's key names that toolchain, so a toolchain update re-executes every
sanitizer lane, and a lane is otherwise fetched as a pass record like any
test. The workloads are declared in `internal/catalog` (`sanitized`): suites
of test products, and the thread sanitizer's harness executables. Each
sanitizer stops at its first report. The address lanes read the leaks the
checkout accepts from `tools/lsan-suppressions.txt`, a keyed source. Every
report fails its lane and is fixed at its cause.

The [weekly wire replay](../../.github/workflows/wayland-mutations.yml)
uses the run ID as a nonzero seed. Replay with
`collider test WaylandWireTests.linux-x86_64 --seed RUN_ID` at the same
revision. The selection keys the seed. The consumed test product keys
the corpus, case count and mutation algorithm. The regular test runs
2,048 fragment cases and the seeded run exercises 32,768. Both run
the signature corpus. Preserve the failing run records and reduce each
failure to a fixed regression. Rerunning a workflow keeps its seed.

Completed sweeps from 28379ca7 through c85f2d20 passed the three
sanitizer jobs. At c85f2d20 each finished before the Linux test job.
This observation applies to those workloads and runner assignments.

## Session testing

The desktop's tests fall in the three tiers of the
[runtime architecture](../architecture/nucleus-runtime-architecture.md#session-testing):

- **Fixture** tests run the desktop in-process over the virtual output
  backend in every Linux lane, hosted runners included. They stay the bulk of
  the suite: a behavior's test belongs here when the fixture can reach it.
- **KMS** tests run `session-kms` and the `gpu-drm` lane where a GPU render
  node is, since the renderer's device contract needs
  `VK_EXT_physical_device_drm` on a GPU, which hosted runners lack. A
  behavior gets a KMS test when only the executables, DRM commits, the
  copy into a virtual display, libinput, or supervision reach it. Each
  session takes the test seat in turn, so a test takes only the samples its
  checks need. It judges behavior and reports no GPU time or frame pacing.
- **Seat** tests run `session-seat` only on a developer's machine, at its
  own request, for what vkms cannot model: real scanout and planes, VRR,
  HDR links, hotplug and VT switching. They also take every
  [measurement](../graphics/render-benchmarking.md) of a session, with whole
  distributions, at the display's own resolution and refresh.

A defect that escapes to a session gets a test in the lowest tier that
reproduces it, written to fail with the defect put back.

## Actions cache

Restore the Windows Go cache before `collider setup --install`. The
Windows role starts downloading the pinned Swift installer while the
launcher builds Collider. A complete download can populate the fresh
runner's local downloads directory before setup opens the entry. Setup
checks the SHA-256 pin and fetches a missing or invalid file itself.
The Windows Collider check initializes Tracy and both Swift Java
submodules before setup so the catalog reads a stable checkout. Run
the Go packages listed by the pinned toolchain concurrently with setup,
except for `internal/winroot`, which requires the installed role. Start
that package as soon as setup succeeds. Require both test groups to pass
and keep their JSON streams separate until both finish.

The SDK and Visual Studio checks can run while Swift installs. Check
Swift only after the installer exits, and fail setup on a missing or
mismatched installation. Each cold digest hashes the inventory already
enumerated for its stamp. The Windows host test uses
the same runner-local digest records as setup. It checks the file list,
sizes and modification times before reusing a digest and compares each
result with the declared role. Keep both the records and the installed
Swift tree out of Actions cache. The pinned 6.4.4 installer alone would consume
about a fifth of the repository budget and still require installation.
Reconsider caching the digest-verified download if the budget grows or
the installer shrinks and a restore beats the download.

The repository's Actions cache, 10 GB evicted least recently used, holds
each OS's Go toolchain, module, and build cache, one entry per `go.sum`,
since Go's build cache reuses what is unchanged within it, and the Linux
role's three entries: the files its trees are assembled from, 3.2 GB under
the lock's key; the Swift tree's alone, 1.1 GB under the toolchain inputs'
key; and the host's packages for one image. The second repeats part of the
first because `hygiene` and a delivery's applications read only the Swift
tree, and restoring every file took longer than anything else in their
setup. Each is an exact
entry without prefix restoration, so a changed lock fetches every file from
its origin once and an entry never accumulates files no pin names. A
missing or incompatible package entry fails activation. Gradle keeps no
cache: its distribution and every artifact it resolves are trees.
Swift builds keep no Actions cache: a job fetches every framework
product whose key is unchanged and compiles only the frameworks a change
touches.

## Diagnostics

Every build job uploads its run records, whatever its outcome. Each failure
appears in the job summary with the end of its log, and compiler errors
become annotations on the changed files. Failure diagnostics follow the
[CI diagnostic artifact contract](ci-diagnostic-artifacts-contract.md).

A lane that fails and passes under one key is reported as two executions
of that lane, never as one result. The sweep's `lanes` job runs the
[lane comparison](ci-diagnostic-artifacts-contract.md#lane-comparison)
over the branch's retained runs once its reproduction jobs have ended,
its own among them, and follows each failure with no pass there to the run
the product store names as the builder of its key. It writes the
comparison to its summary and keeps the JSON as `lane-comparison`. The job
reads this repository's runs with `actions: read` and the store as anyone
reads it. It retries nothing and gates nothing: no job needs it, the
inventory does not wait for it, and it succeeds whatever it finds. A
rerun's pass still stores the lane's result as before; the comparison is
how the earlier failure stays visible beside it.
