# CI architecture

## Invariant

Every CI job runs on a GitHub-hosted runner. No machine the project owns runs
an Actions runner, holds a builder account, or keeps state a CI job depends
on. Each job starts from an empty runner and carries warm state only as
products fetched by key from the attested product store, and as the Actions
cache entries that save compile time without ever deciding whether a task is
current. [Collider's architecture](collider-architecture.md) defines keys,
the store, and execution.

[Missing machines](#missing-machines) defines what a run shows when GitHub
has no machine for one of its jobs.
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
  run there, against the test tree. Bitmeadow never renders on a software
  driver, so every lane that draws needs a GPU: `gpu-headless` needs a GPU
  render node, and the `gpu-drm` and `session-kms` lanes also the test seat
  `collider setup --install` adds. They run by hand.

The `linux (prepare)` job prepares the role once for a run, as two caches
its other jobs [restore](../../.github/actions/linux-role/action.yml).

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
before Collider tests and product builds, and verify both
its version and its build number. No build action reads the selection,
because the [confinement](collider-architecture.md#macos-confinement)
finds the declared Xcode among the runner's applications.
Reconsider supplying a separate toolchain only if image availability
blocks a required compiler.
Account for distribution permissions, contributor access, transfer cost,
storage, integrity verification and compatibility with the runner OS.

## Events and trust

The manually dispatched [CLI delivery workflow](../../.github/workflows/cli-candidate.yml)
builds the [standalone CLI](../distribution/bitmeadow-command-line-tool-plan.md#standalone-cli-distribution)
on main. Its job signs a GitHub build provenance attestation over the
executables and their manifest, checks the detached bundle and stages a
workflow artifact. The build job has no product store or release write
permission. A separate job in the `bitmeadow-sdk` environment uses the same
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

Protected verification is a push to `refs/heads/main` of
`bitmeadowhq/bitmeadow` running `ci.yml` from that ref. `plan` decides that
once and every job that publishes or records asks it. Only a protected
run's `plan`, product and `verdict` jobs get a token that writes the
product store and an OIDC token that signs proofs; the proof binds each
product and record to that workflow and ref, and every reader verifies it.

Each workflow that signs has an identity of its own, and a
[reader](../../collider/internal/product/verify.go) accepts from it only
the records that are its own. The signing jobs stay in those files: a
reusable workflow signs under its own identity, which no reader accepts.

| Workflow | What readers accept from it |
| --- | --- |
| `ci.yml` | Products, tested candidates, the [record of Collider's tests](#selecting-colliders-tests), and an attempt's opened and closed inventories |
| `qualify.yml` | Reproduction records, qualifications and its own closed inventory |
| `reproduce.yml` | The swept inventory |
| `deliver.yml` | Promotions |

`ci.yml` signed reproductions, qualifications and promotions before those
had workflows of their own. Those records stay valid, and Collider writes
no new one there.

[Qualification](#qualification) is `qualify.yml` dispatched on the same
ref. It grants no product and no candidate, so it can only complete what a
push already tested.

A [delivery](#delivery) is `deliver.yml` dispatched on the same ref. Its
job that reads a version back signs the promotion.
It grants no product and no qualification, so a delivery can only hand on
what verification and qualification recorded. The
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

A job is a machine. A push requests one more only for another operating
system, to keep untrusted work apart from a credential, for evidence that
must come from an independent machine, or to finish sooner. Join two jobs
only where machines are scarce or the second finishes nothing sooner. The
systems therefore differ on purpose:

| System | Jobs of a push | Why |
| --- | --- | --- |
| Linux | `linux (sdk)`, `linux (tests)`, `linux (android)`, `linux (tracy)`, `linux (hermes)` and one for each sanitizer, beside `linux (prepare)` and `linux (collider tests)` | Machines are plentiful. In [one full run](https://github.com/bitmeadowhq/bitmeadow/actions/runs/52061811034) six product jobs held 2,774 s of work and the longest took 593 s. |
| macOS | `macos` | GitHub often has no Mac to give, so one machine runs the products and then Collider's tests, and a push with neither requests none. |
| Windows | `windows` and `windows (collider tests)` | In that run the product job took 739 s and Collider's tests another 337 s, which would have made one Windows job the last to finish. Each runs only with work. |

A job is named for its system and what it does there, and a system's only
job by the system alone. One name serves GitHub's list, the job's run
records, its registry share, the waits of other jobs and the gates of a
release, so Collider [makes it in one place](../../collider/internal/cirun/names.go).
The jobs of a matrix take their name from their matrix value and have no
`name` in the workflow: GitHub shows a name written as an expression
unexpanded when the job is skipped.

GitHub Actions schedules work across machines and Collider schedules it
within one. The product jobs name no task: `plan` gives each its
selection. A job that cannot produce a task it names records the failure
for the run's attempt, on the store in a protected run and among the
run's artifacts in a pull request, and the jobs awaiting that task stop
with its reason. A job that ends without recording one, as when GitHub
never gives it a runner, stops them too: they watch the job the plan names
for the task. A retried attempt waits afresh.

Every miss belongs to one job. A job imports each product as it arrives and
never waits for another job as a whole: two systems that exchange products
in both directions would deadlock. The catalog rejects forward edges,
self-dependencies and duplicate names. The plan's `keys` cover every
resolved input, and a plan that lacks one fails, because a job passes over
a key it has nothing to compare with. A task waiting on an output
digest derives its key once that input arrives. The plan can limit
publication to an opened inventory but cannot grant signing authority.

When changing placement, change the workflow's job and matrix values with
the names Collider makes, and keep the name of the step that tests
Collider, which the [verdict](../../collider/internal/cirun/cirun.go)
reads. Preserve the attempt number across failure records and the verdict.
Keep each task's key, result, log and blocked dependents available if
another task on the same runner fails.

On ordinary runs the Mac requests one Xcode machine after planning, when
the plan leaves it products to build or tests of Collider to run. Collider
verifies that the expanded build roots agree with the planner's
assignments. Only those roots may execute. The Mac produces its tasks first
so downstream jobs can proceed. Its tests of Collider and the launcher run
even after a product failure. The verdict reads their step separately as
the Mac check and recognizes an unassigned runner for both outcomes.

The hosted Mac checks run as an unprivileged account with an empty
environment, a disposable clone and private caches. The runner's home,
command files and checkout are inaccessible. Workflow commands are
disabled while the check runs. The runner streams only Collider sandbox
reports to a read-only file. This lets the test match a real kernel
denial to its random report tag without access to the unified log store.
No product step follows the check.

- Collider checks run the Go suite on Linux and
  [what a change reaches](#selecting-colliders-tests) on macOS and Windows,
  and check the launcher wherever they run. Linux and macOS enable the race
  detector. Windows gives the C
  compiler to isolated build actions only. Its job reports the five
  slowest tests in each of `framework`, `plan` and `winroot` from the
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
- `linux (prepare)` supplies the prepared role to the run's Linux jobs.
  It has read-only repository access and needs no signing identity.
- `hygiene` runs `tools/check-hygiene.sh` over the whole tree on the Linux
  role with `collider toolchain swift-format`, the pinned Swift tree's, so
  it formats as every developer's does.
  The licenses section checks pinned components, vendored files and
  Skia archive coverage against the [inventory](../../third-party/inventory.json).
  The docs section checks local inline links and headings, domain paths,
  unique names, index coverage and opening plan statuses. The pre-push
  hook also checks these on Markdown-only changes.
- `plan` runs `collider ci jobs`: it derives every key without building and
  assigns each unresolved task to one job by role and build group.
  Every job resolves its selected tasks and verifies their prerequisites.
  Unrelated hits in the same group need no further lookups. A system
  without work has no product job.
  The Linux role's preparation, `hygiene` and the Linux Collider check read
  nothing of the plan: they start beside it and run
  even when it fails. Plan against declared toolchains even
  on a runner missing those tools. Keep the whole plan in the run's
  `hosted-plan` artifact. Each product and reproduction job reads the key
  map from that file and checks its own keys against it. A missing or
  empty map fails the job. Even compressed, a full map can exceed the
  Linux process limit for one environment variable. A protected plan
  records itself in the store as
  the attempt's opened [inventory](#release-qualification) before any job
  publishes, and fails when it cannot.
- The product jobs are `macos`, `windows` and the parts of `linux`. Each
  starts at once, executes its own tasks, and awaits every other job's
  products: on the store in a protected run, through the run's artifacts in
  a pull request. Each must derive the keys `plan` derived, so roles that
  disagree on a task's inputs fail at that task with both keys. A protected
  job publishes what it executes.
- `verdict` runs `collider ci verdict` once every job above has ended,
  however it ended, on protected main and on a pull request alike. It says
  how each job ended, a failure apart from a job no machine ever took, and
  judges each release alone against its
  [closed requirements](#release-qualification). It fails when a job or a
  release failed, and a missing machine fails nothing. Its record is the
  `verdict` artifact and the job's summary. On protected main it also
  signs the tested candidate and records the attempt's closed inventory.
  A pull request publishes
  nothing, so its product jobs keep their results as artifacts, and
  `verdict` reads those beside what the store already held. On protected main
  it then looks in the store for the join of the packages it passed.
- `join` joins the packages of the platforms that passed and resolves the
  result as an [application does](#release-qualification). A protected job
  publishes what it makes, as the jobs above do. It is skipped when an earlier
  push joined the same packages.

Split a system into more jobs only where independent work saves more
elapsed time than the added setup and product transfers cost, and keep
portable work off the Mac where its inputs and consumers allow. One machine
holds all of Linux's work, at about the cost of two and close to
[twice the time](collider-build-qualification.md#role-trials). A test-only
miss still selects just the outstanding work. Collider's action queue
charges slots, estimated memory and transient disk together. It reserves 2 GiB of available memory and
5 GiB of free disk at startup. BitmeadowUI whole-module compiles share a
single heavy slot. Two simultaneous variants once
ran for over eleven minutes against about two minutes for one compile.
Independent light actions can still proceed.

GitHub grants permissions to a job, so leaving a token out of one step
isolates nothing. Collider's Windows and Linux tests hold no credential.
The Windows toolchain installer and tests run with runner privileges, so they could
share a publisher's machine only under a restricted account without access
to workflow commands, signing or package credentials, as the Mac's do.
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

### Qualification

A push shows that a revision's packages pass their checks. Qualification
shows that another machine builds the same bytes, which equal inputs alone
do not establish: a compiler can
[answer one input in two ways](collider-build-qualification.md#linux-compiler-reproduction).
A second checkout on the machine that built them is no independent
evidence. Request it only for a
revision that is to be released: a mismatch can then appear later than the
push that caused it, and revisions that never ship cost no machines. A
sweep cannot qualify a build.

Take the candidate digest from `collider ci undelivered` and start
[`qualify.yml`](../../.github/workflows/qualify.yml):

```sh
gh workflow run qualify.yml --ref main -f candidate=DIGEST
```

The dispatch requires the signed candidate at the main SHA resolved when it
starts. No push cancels or retargets the run, and a replacement candidate
at the same revision requires a new selection.

- `plan` verifies the candidate and selects its packages' inputs that have
  no verified comparison. It holds no credential.
- `reproduce (linux)`, `reproduce (macos)` and `reproduce (windows)` each
  rebuild their system's share on a fresh runner at a separate checkout
  path, compare all outputs, sign only matches and preserve differences. A
  system with nothing left to compare requests no machine, and an
  interrupted run leaves its matches reusable by product digest and key.
  Every product they compare exists already, so none waits for a build.
- `verdict` judges each package on the candidate's original checks and the
  comparisons recorded so far, and signs the qualification of each that
  lacks nothing.

### Delivery

Wait for [qualification](#qualification),
then review the qualified revision and changes before starting
`.github/workflows/deliver.yml`:

```sh
gh workflow run deliver.yml --ref main
```

A version therefore gathers the commits since the one before it, and a
fix reaches applications when someone releases it. The command names no
number: the delivery [finds it](../distribution/swift-sdk-distribution.md#publication-contract).
No tag starts a release, because a tag would stand before the release had
passed. Only `main` is released. To share a branch before it merges, publish
a [preview](#previews). To try one on this machine alone, replace the package
with a local export through `swift package edit`.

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

A delivery tests no platform and needs only Linux runners. CI
[checked each package](#package-qualification) on the push, so a delivery
never waits for a Mac or a Windows machine.

- `select` runs `collider ci undelivered`. It plans nothing and builds
  nothing. Every later job is skipped when the newest version exposes the
  packages.
- `assemble` runs `collider ci assemble` at the selected revision. It takes
  each platform's package from the store, requiring the key and the digest
  its qualification names, renders their documentation and joins them into
  `sdk.release`, which `sdk.resolution` resolves with SwiftPM before
  anything of the
  [version](../distribution/swift-sdk-distribution.md#publication-contract)
  is public. It builds nothing of a platform, and takes all three from the
  store when the revision's push joined the same platforms.
  `collider ci changes` compares the release's
  interfaces for each platform with those of the newest public version that
  carries it and lists the commits since the newest version. A failure of
  any of these publishes no version.
- `publish-sdk` advances the version from the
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
  rerun alone. GitHub refuses the job's token a revision whose workflow files
  differ from the tip of `main`, and an owner then creates the tag with the
  command the job prints.

The steps that need one machine and one credential share a job, and no
others do. The publisher's credential stays out of every job that runs built
code. A delivery's jobs
check out the revision they deliver, while the workflow itself comes from the
tip of `main`.

The version tag starts the public samples in the SDK repository, through the
workflow the package carries. Their builds never delay a delivery or require
publisher credentials. The
[publication contract](../distribution/swift-sdk-distribution.md#publication-contract)
owns retry and version semantics.

### Previews

A pull request never publishes. Someone can publish what its run built as a
[preview](../distribution/swift-sdk-distribution.md#previews) by naming it to
`.github/workflows/preview.yml` on protected `main`:

    gh workflow run preview.yml --ref main -f pull-request=12

- `select` runs `collider ci preview`. It accepts an open pull request from a
  branch of this repository, never a fork, whose newest commit has a finished
  run with a successful `join`. It prints that run, the commit and the
  preview's name.
- `publish-sdk` receives the archive that run joined and publishes it. It
  runs `main`'s publisher and nothing of the pull request, whose own jobs
  never hold the credential.
- `sdk-publication` reads the public preview back as a delivery's does. It
  records no promotion, because a preview qualified nothing.

GitHub runs a pull request's jobs on its merge with `main`, so a preview
holds the branch as it would be once merged. It carries the platforms that
passed there. A run's archive is kept for 14 days; rerun the run for a later
preview.

The [development build contract](../distribution/swift-sdk-distribution.md#development-builds)
defines application access to retained main and PR builds.
It keeps temporary consumption independent of preview publication.

### Missing machines

Every catalog task declares its [scope](../../collider/internal/catalog/scopes.go):
the targets it verifies or delivers, or shared when it serves every target
alike, as a source generator does. Its role still names the machine that
executes it. The Linux role hosts `linux-x86_64`, `android-arm64` and
`wasm32-unknown-wasip1`. The macOS role hosts `macos-arm64`. A task for
several targets needs each of them. Build
groups only partition jobs.

Every run selects every hosted task, whatever machines GitHub has that day.
Nothing is switched off by hand. GitHub ends a job it finds no machine for,
and that job tested nothing, which is not a failure of what it would have
tested:

- Each role's jobs are chains of their own, so the other roles' jobs finish
  and publish. A job that waits for a product of the missing role stops
  once it sees that role's job end without a machine.
- `verdict` leaves a platform's package
  [untested](#release-qualification), not failed, when all it lacks was the
  work of such jobs. The other platforms' packages qualify.
- `verdict` lists the jobs that failed apart from those no machine ever
  took, and passes when only machines were missing. An attempt is complete
  only when every job succeeded or had nothing to do. The run itself still
  ends as failed, because GitHub counts the job that way.
- Rerunning the failed jobs once a machine is there qualifies the platform
  at the same revision.
- A [delivery](#delivery) can leave an untested platform out of a version,
  with a reason, and a later version adds it.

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
candidate jobs run once per host. Linux also installs what the Bitmeadow CLI
downloads: it installs the Android ZIP and builds Counter for Web against
the candidate SwiftPM pin. It verifies each public download against the
descriptor of the resolved release before `ci published` records the
package.

A platform's package is everything its version needs of that platform, and
its [record](../../collider/internal/release/task.go) names the platform of
each download. They are build products, and none is published by itself.
SwiftPM or the CLI installs a platform:

- `sdk.package.linux`, `sdk.package.macos` and `sdk.package.windows` are
  SwiftPM's. Each native role builds its own slice, and the
  package holds that slice, a manifest that names only that platform, the
  usage instructions and the SDK skill. Each passes that target's
  `sdk.release-check`.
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
and qualification.

After `verdict`, the `join` job joins whichever packages it passed with
`collider ci assemble --rehearse`, and `sdk.resolution` has SwiftPM resolve
the result in a [root](collider-architecture.md#linux-environment) without a
network. So a failure of the join or of the documentation shows on the push or
pull request that caused it, and a platform that waits for a machine holds
nothing up.

`sdk.docs`, `sdk.release` and `sdk.resolution` are tasks like any other: a
protected `join` publishes them under keys that hold the packages, the
toolchain and the code that joins and resolves them. `collider ci joined`
looks for them after the verdict. When the store holds them, `verdict` writes
the [index of the run's packages](../distribution/swift-sdk-distribution.md#development-builds)
from the check's record and `join` is skipped. A push that lacks a platform is
always joined, because the release tells which newest version carries it. So is
a pull request, whose archive a [preview](#previews) publishes.

A package a pull request built is in no store. The job that built it shares it
with the run, and the join takes it by the digest the verdict names.
Changing one platform's packaging leaves the other
platforms' packages reusable.

`collider ci jobs` gives each release the closed list of what it requires,
which follows from its targets:

- **Gates** are the jobs that check the revision itself: `plan`, `hygiene`
  and the Collider check on the Linux role, where planning and hygiene run,
  and the Collider check on each role that hosts one of the release's
  targets. A Collider check with nothing to run stands on the
  [record](#selecting-colliders-tests) that its tests passed under this
  revision's keys, and the evidence names that record.
- **Checks** are every hosted task whose targets are all among the
  release's, every shared task, and everything the release reads. A task
  for several targets needs each of them.
- **Inputs** are the release and what it reads. Each needs a
  [reproduction record](collider-architecture.md#product-store).

A release qualifies when every gate succeeded in the tested push, the store
holds a product under this revision's key for every check, and it holds a
reproduction record for every input. A failed or cancelled job
leaves its tasks without products and blocks only the releases that require
them. The verdict names every requirement that lacks evidence, and how the
attempt leaves the release:

- **tested** means the protected push passed the gates and all required
  products verified. Its signed candidate identifies the closed inventory,
  push attempt, targets, checks and input digests. Qualification expires
  for an unqualified candidate after 14 days. Verify the revision again
  to obtain fresh evidence.
- **qualified** means the selected candidate also has a verified independent
  comparison for every input. Historical qualifications remain valid.
- **untested**: everything missing was the work of jobs no machine ever
  took, as when GitHub has none to give. GitHub calls such a job cancelled
  or failed. It has no runner and no steps, and it shows nothing against
  the release. A task that could not be tried because it reads such a job's
  product counts the same.
- **failed**: a job that ran left something without evidence, whatever else
  had no machine.
- **passed**: nothing is missing in an attempt that publishes nothing, as a
  pull request's. Its products need no reproduction record there, and
  nothing records it, so it qualifies nothing.

The qualification plan and final verdict both verify the selected digest,
closed inventory, original gates and current signed products. Only
reproduction records may advance between them. The first qualification of a release at a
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
the opened inventory before any job publishes. `verdict` records the closed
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

The sweep fetches each release on every role that hosts one of its targets.

### Package qualification

Collider builds and checks the packages. It builds and runs no application
against a finished one. That belongs to the
[samples](https://github.com/bitmeadowhq/samples) and other external
projects, which use the SDK as any developer does, and no package or
release waits for them.

A package qualifies on what CI checks of its own target: the tests of the
code it holds, its interfaces and symbols against their baselines, and
the contents of its archive. `sdk.release-check` judges the Linux, macOS
and Windows slices, `android.distribution` verifies the Android candidate
against its manifest, and `web.distribution` seals the browser's.

- Before a release, the samples'
  [candidate workflow](https://github.com/bitmeadowhq/samples/actions/workflows/candidates.yml)
  builds and exercises every sample on each platform and under Proton
  against the packages a run joined. Someone starts it.
- After a release, the version's tag starts the samples against it.
- Collider only resolves a release, before and after it is public, because
  a version that SwiftPM cannot resolve must never be published. The
  resolving package has no sources.

A framework's own test may need the package to compile: the browser has no
Swift Testing, so `test.gpu-view.web` builds the GPUView scenarios with the
browser SDK, and `test.rendering.web` a page of everything a window composes.
Both need a hardware GPU and run only by name.

The [iOS SDK check](../../.github/workflows/ios-sdk.yml) runs weekly or
by dispatch outside the release graph. It archives an unsigned client
on the Xcode role. With the iOS 27.0 runtime installed it also launches
the client and runs deterministic phone and tablet checks in disposable
Simulators. The packaged client repeats layout on the SDK-matching
runtime when available and reports a missing runtime explicitly.
This tests UIKit lifecycle and layout without Metal output.

No hosted task starts an emulator or a browser to judge GPU output. Both draw in
software there, which judges no phone and no GPU. The WebAssembly
comparisons do start headless Chromium: they compare computed results with
the native build's and draw nothing.

### Selecting Collider's tests

Linux runs every test of Collider on every push, beside the plan. It needs
a machine for them in any case, and most judge nothing of the system.
Windows and the Mac run only what can differ there and has changed since it
last passed. [One package](../../collider/internal/selftest/selftest.go)
holds the rules, and no workflow filters a path:

- **Which packages.** One whose own code or tests Go builds for some systems
  and not others, or that asks which system it runs on, where the system has
  a test of it to run. The tests of keys, commands and declarations in such
  a package judge what every host derives alike, so Linux alone runs them.
  Each hosted job still holds the keys it derives against the plan's.
- **When.** Each package has a key for each system: the Git objects of its
  tests, their data, every package they import or run, and the declared
  files they read beside those. The Go version and modules, the roles'
  declarations, what starts the tests, the selection's own rules and the
  verification workflow are in every key.
- **What counts as passed.** The verdict of a protected push signs one
  record for each system with the key of every package that passed. It
  writes it once that system's job has succeeded and ran everything the
  record before lacked. A failed Linux job does not undo a pass on Windows.
  A pull request reads the record and never writes it.
- **What catches a missing input.** The jobs check out only the files that
  keys cover, so a test that reads another file of the repository fails.
  The Linux run and the weekly [sweep](#registry-scheduling), which runs
  every test on Windows and the Mac in a whole checkout, catch the rest: a
  changed runner image, and a package that turns out to differ by system.

A gate never passes on a skip alone. The verdict derives the keys again, and
a job that was skipped with a package outstanding, or that ran less than
this revision needs, leaves the gate open. The plan's summary names what
each system runs. `hygiene` checks every section of the whole tree on every
push.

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
does. A fresh runner of each role, with no product cache,
derives the plan's keys, fetches each candidate in fetch-only mode against
them and executes nothing. A release the store lacks, a key that differs
from the plan's, a proof that does not verify and a download that differs
from the stored digest each fail the job. The summary names what each
role fetches and the tasks the store holds no product for.

Beside the products the sweep runs every test of Collider on Windows and
the Mac, whatever a push [selected](#selecting-colliders-tests). Dispatch it
with the `collider` trial to run those alone. They record nothing.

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
[runtime architecture](../architecture/bitmeadow-runtime-architecture.md#session-testing):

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

For the [external window test](../../integration-tests/session/Tests/SessionIntegrationTests/ExistingDisplayTests.swift),
set `BITMEADOW_TEST_WAYLAND_DISPLAY` to an absolute socket path. Only the
own-seat lane takes this input and keys on it. The user manager launches
the fixture in `app-graphical.slice` with that socket as its display.
The application unit ends with the test unit. The test launches no session.

On a Mac, `mac-display` is what `session-seat` is on Linux. It builds in the
`sdk` configuration, or in `debug` when asked. Its suites use
`NSWorkspace` to launch apps that fill the logged-in user's display, so it runs only
when named and confirmed with `--interrupt-desktop`, and alone.

A defect that escapes to a session gets a test in the lowest tier that
reproduces it, written to fail with the defect put back.

## Actions cache

Restore the Windows Go cache before `collider setup --install`. The
Windows role starts downloading the pinned Swift installer while the
launcher builds Collider. A complete download can populate the fresh
runner's local downloads directory before setup opens the entry. Setup
checks the SHA-256 pin and fetches a missing or invalid file itself.
The Windows Collider check initializes Tracy and both Swift Java
submodules before setup so its tests read a stable checkout. Run
the selected Go packages concurrently with setup,
except for `internal/winroot`, which requires the installed role. Start
that package, when it is selected, as soon as setup succeeds. Require both test groups to pass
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

The Actions cache shares one Go toolchain and module entry per OS,
architecture and dependency set. Populate it before tests run. Keep
the check and product object caches separate so the faster product job
cannot displace race builds. Only these object caches use prefix fallback.
Go validates the inputs of each reused build.

Linux stores host packages by runner image, the Swift archive by SHA-256
and all other environment downloads by lock digest. Exclude the Swift
archive and lease files from the last entry. Hygiene and the public
SwiftPM check need only Swift and the host packages. The join rehearsal
and delivery assembly restore the full cache.
Both run DocC in the Linux compile environment, which also reads the
runtime, compiler, native and tools trees, and SwiftPM in one that adds
unzip. Each Linux entry requires an
exact match. A changed environment lock can reuse the Swift archive. A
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
