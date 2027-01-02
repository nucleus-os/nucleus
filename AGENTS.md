# Bitmeadow Agent Guide

Bitmeadow is a Swift 6.4 platform for native applications, a Linux desktop
and real-time graphics. Read the owning document before changing an area.
[The documentation index](docs/README.md) gives the execution order.
[Runtime architecture](docs/architecture/bitmeadow-runtime-architecture.md) and
[Collider architecture](docs/collider/collider-architecture.md) describe current
behavior. For module, platform, dependency or public API changes also read
the [system qualification](docs/architecture/system-architecture-qualification.md#baseline-review)
and [framework dependency rules](docs/collider/collider-architecture.md#frameworks). For changes
to build inputs, recipes, module boundaries or CI scheduling, read the
[Collider build qualification](docs/collider/collider-build-qualification.md).
Check which products must rebuild, which should remain reusable and which
tests must rerun. Compare the plan, resolved keys and run records.

Before desktop architecture work, read the
[Bitmeadow desktop vision](docs/strategy/bitmeadow-desktop-vision.md) and the architecture
that owns the change. Use the vision to identify the user-visible outcome
and the evidence needed to judge it. Check current behavior against the
implementation and qualification records.

## Local environment

- Before starting work, read `AGENTS.local.md` at the repository root if
  it exists and has not already been loaded. Its machine-specific
  instructions supplement this guide.
- Keep machine-specific configuration and instructions out of tracked
  repository files.

## Repository map

- `frameworks/` owns the portable frameworks. `frameworks/foundation/`
  holds geometry, physical keys, clocks, synchronization, resource
  ownership and diagnostics. The others hold the domain values, host
  contracts, layers, the render model, UI and the application model.
- `backends/skia/` owns the renderer, text shaping and their native
  bridges. `backends/vulkan/` and `backends/metal/` own device
  submission. `platforms/apple/` owns the shared Metal presentation
  path for the AppKit and UIKit hosts in `platforms/macos/` and
  `platforms/ios/`. Android owns its host in `platforms/android/`.
- `platforms/linux/window-client/` owns the Linux application host and shared Wayland
  client stack.
- `desktop/compositor/` and `desktop/shell/` own the Linux compositor and
  desktop UI. `desktop/session/` owns the session contracts, supervisor
  and packaging. `desktop/config/`, `desktop/ipc/` and `desktop/control/`
  carry configuration, transport and control contracts and services.
  `platforms/linux/system/` holds the Linux system adapters, beside the
  accessibility and dmabuf import adapters.
- `frameworks/gpu/` owns general GPU contracts, math and profiling.
  `backends/metal/` also implements them. Each consumer supplies its shaders.
- `frameworks/ui/Sources/BitmeadowUI/Layout/` owns automatic view layout.
  Keep the solver internal to BitmeadowUI.
- `bindings/wayland/`, `bindings/vulkan/`, `bindings/tracy/` and `bindings/cef/` hold
  integrations. `third-party/` holds pinned dependencies.
- `collider/` is the Go build tool. Its `internal/modules/` declarations
  own the module graph. Its `toolchain/` pins toolchain inputs and
  pkg-config definitions.
- `sdk/` owns the `Bitmeadow`, `BitmeadowDesktop`, `BitmeadowGPU` and
  `BitmeadowFoundation` facades and the tests that consume them.
  `sdk/package/` supplies the published SDK root and its agent skill.
- `integration-tests/` exercises public interfaces and cross-product
  contracts and holds the rendering benchmarks.
- Samples live in the separate public `bitmeadowhq/samples` repository and use
  Bitmeadow only through the published SDK. Their own CI tests each new
  version, and release candidates on request. Keep Bitmeadow CI independent of
  the samples checkout. Applications that use a finished SDK belong there or
  in other external projects: Collider and CI build and run none, and no
  release waits for one.
- `docs/`: every architecture, contract, plan, and research document.

## Engineering posture

- Keep the [compositor](desktop/compositor/NOTICE) and
  [shell](desktop/shell/NOTICE) GPL-3.0-only. Keep both implementations
  out of SDK dependency closures.
  Reusable platform code remains Apache-2.0. Preserve third-party terms.

- Keep proprietary engine features, editor and asset tooling, commercial
  strategy and unreleased product plans in the separate private repository.
  Public code and CI must build without private dependencies. Use independent
  fixtures for shared SDK capabilities.

- Order engineering work solely by technical dependencies, correctness,
  architecture and maintainability. Keep the [product strategy](docs/strategy/bitmeadow-product-strategy.md)
  and [launch readiness](docs/strategy/compositor-launch-plan.md) separate from
  that decision. Launch goals, audience growth and fundraising never
  reorder engineering work. [NuComp](docs/strategy/bitmeadow-brand-architecture.md)
  is a provisional product name. `nucomp` is the desktop's command, and
  `bitmeadow` is reserved for the [application tool](docs/distribution/bitmeadow-command-line-tool-plan.md).
  Keep every other installed identifier.

- Declare each direct import for its actual platforms. Check both the
  source and Collider graph. Use `collider graph` for target paths.
  Keep build tools, tests and link-only inputs distinct. Declare each
  module's domain, and its shipping targets when it serves only some:
  its directory grants no dependency access. Declare a module with the
  owner of its directory, at `<owner>/Sources/<Module>` or the category
  for its kind. Collider's layout check rejects any other placement.
- Give each change a domain owner. Keep platform details in adapters,
  select implementations at product assembly and preserve explicit
  state ownership, cancellation and lifetime rules. Document unchecked
  operations at the boundary. Add a framework only for a concrete
  boundary. Keep a focused test with its owner.
- Review new public exposure and re-exports against an external consumer.
  Update declarations, callers, SDK export, fixtures, editor and CI path
  references together when moving a module.

- Build the ideal long-term design. No compatibility shims, parallel old paths,
  feature flags, or deprecated wrappers: delete a replaced API and fix every
  caller in the same change, along with any dead code that falls out.
- Hard-require modern platform features (Vulkan, kernel, toolchain) where they
  fit; failing clearly when one is missing is correct.
- The Bitmeadow SDK supports one Swift version, 6.4.4. Use Apple SDKs 27
  or later with deployment targets of macOS 27, iOS 27 and iPadOS 27. Keep
  framework builds and SwiftPM manifests aligned with these minimums.
- Follow macOS patterns for compositor work and Apple platform patterns for
  application frameworks, then account for Linux constraints.
- Internal contracts whose producer and consumer ship from the same build carry
  no version fields and no magic bytes. Add either only for a concrete need you
  state beside it: independently deployed endpoints, or a parser that must
  resynchronize or tell formats apart. Persisted state migrates once or resets.
- Swift visibility follows the consumer: `public` only in the public
  frameworks, the supported products (`Bitmeadow`, `BitmeadowDesktop`,
  `BitmeadowGPU`, `BitmeadowFoundation`, `BitmeadowSessionProtocol`) and the
  modules they re-export, which Collider declares and whose interfaces it
  verifies; `package` for first-party cross-module API; `internal` or
  narrower otherwise. A public interface imports only public frameworks.
  Facades re-export with `@_exported import`. No SPI for tests or
  first-party code.
- New or changed `public` API carries a doc comment in the same change: it is
  the SDK's published documentation. Update the SDK skill in the same change
  when it alters what the skill teaches.
- Scope work by files, dependencies, and risk. Never give wall-clock estimates.

## File modifications

- Make targeted edits with the native edit tools, so that each change
  renders for review. Claude Code uses Edit and Write. Codex calls
  `apply_patch` directly. A targeted edit is any change you write out
  yourself, however many files it touches.
- Never write file content through the shell for such an edit: no
  redirects, heredocs, in-place editors or inline scripts. If an edit
  fails, reread the file and retry with corrected context. Never work
  around a denial. If you made an edit through the shell, stop and tell
  the user.
- Use commands for mechanical work: moving, copying and deleting files,
  formatting, generation, dependency management, semantic refactoring,
  binary assets, and one transformation applied across many files, such
  as a rename or the same compiler fix at every site. Say what a bulk
  change will do before running it and inspect the diff afterward.
- Never discard uncommitted changes with Git, as `git restore` and
  `git reset --hard` do. Undo your own edit with the edit tool.
- Use the shell for inspection, searches, diagnostics and output capture.

## Working in the repository

- The user edits concurrently. Never revert changes you did not make.
- Commit and push on the current branch, `main` included; branch only when
  asked or for a parallel track. Rebase unpublished commits onto an advanced
  upstream.
- Local checks never hold back a push to `main`: hosted CI judges every pushed
  revision. Push once the change is ready, let checks still running finish
  afterward, and fix what they or CI report in a follow-up commit. The
  pre-push hook still runs on every push.
- Parallel tracks each take a Git worktree on their own branch, since `main` is
  checked out once. Run `collider setup --install` in a new worktree for its
  submodules. Land a track through the local `main`: in the main checkout run
  `git pull`, rebasing any unpublished commits it holds, rebase the track onto
  `main` and start the checks the rebase affects, then in the main checkout run
  `git merge --ff-only <track>` and `git push`. The push publishes those
  commits too. Stop and say so only if uncommitted changes there block a step.
  Then remove the worktree and its branch. Git refuses to remove a worktree
  that holds submodules: once `git status` there is clean, use
  `git worktree remove --force`. Never run `git submodule deinit` in a
  worktree, because every checkout shares submodule registration.
- Worktrees share the machine. Collider shares built results between them,
  makes lanes that hold a seat take turns, and runs a benchmark lane or a
  lane on the machine's own display only while no other checkout's work
  runs. `collider locks` shows who holds or waits for what. Nothing
  arbitrates a program started outside Collider.
  Change `tools/session-testing` in one track at a time, because its installation is
  machine-wide and the other tracks' seat lanes refuse one that differs from
  their sources.
- Language servers serve the repository to editors and agents: `collider lsp`
  runs SourceKit-LSP against Collider's frameworks, and `collider --gopls`
  runs gopls for Collider.
- Invoke Collider directly in the checkout. Keep its output and exit status
  intact. Use `collider runs`, `collider logs` and `collider report` for
  follow-up instead of shell pipelines or wrapper scripts.
- Scope test runs to what a change affects: `collider test --changed` runs the
  lanes that cover changed code and lists those it leaves out. Run a lane it
  lists when the change touches what that lane checks. Add `--debug` while
  iterating: an edit compiles several times sooner without optimization, and
  hosted CI tests the optimized code. Leave it out for a lane that measures
  time, allocations or frames. Run wide only when asked, or for a change to
  the toolchain, build flags or a contract many modules share. Hosted CI runs
  every suite that needs no GPU or seat.
- Build and test only through the `collider` command; the `collider` skill
  documents it. On a fresh clone, `tools/collider setup --install` installs
  the command; after that, run `collider`, never `tools/collider`. The
  exception is Collider's own Go code: run `collider --go-tool test ./...`
  from `collider/` before claiming its tests pass. Never invoke the built executable under `.bitmeadow/bin`
  directly. Each host builds its own role (macOS, or Linux x86_64 with
  Android) and fetches the other role's tasks from CI's attested product
  store; [CI architecture](docs/collider/ci-architecture.md) defines both.
- Hosted CI plans each pushed revision and runs only the role jobs with work.
  Check the hosted result for each pushed source revision; a newer push to
  `main` cancels the run in progress, and its run then covers both. A
  Markdown-only push starts no run. A push never publishes the SDK. Release a
  version only when the user asks for one, with the `release-sdk` skill.
- Every clone sets `git config core.hooksPath tools/git-hooks`. Its
  post-checkout hook links the main checkout's `AGENTS.local.md` and
  `CLAUDE.local.md` into a new worktree. Its pre-push
  hook runs `tools/check-hygiene.sh --changes` over what the push sends; CI's
  hygiene job runs the same checks over the whole tree (Swift formatting; no
  `Synchronization.Mutex`, since ThreadSanitizer cannot see its contended
  locks on Linux, so shared state uses `BitmeadowSynchronization.Lock`;
  Collider's `gofmt`, `go mod tidy`, and `go vet`; the Collider skill against
  Collider's command tree; and `shellcheck`). `--fix` rewrites what is
  mechanical, regenerating the skill. Never bypass the hook with `--no-verify`
  to push a failure. Keep repository-wide reformatting out of functional
  changes.
- [Measure anything the GPU influences](docs/graphics/render-benchmarking.md)
  (benchmarks, profiles, traces, frame pacing, latency) on the physical
  display that GPU drives. Record the display mode, render and scanout
  devices, clock policy and background load. If that display is unavailable,
  report the measurement as outstanding.
- Headless and virtual runs judge correctness only. A test there may use a
  timeout, step a fake clock or check order, but it never passes, fails or
  reports on how long GPU work took or how smoothly frames arrived.
- Never check in the records a benchmark or profile exports. Write them below
  `.bitmeadow/` and record the findings in the owning document. Git ignores
  `*.csv`: only a file that a build or check reads earns an exception in
  `.gitignore`.
- Test behavior and runtime contracts, never source shape or whether a
  declaration exists.
- Containers never reach external networks: acquisition runs on the host first.
  If container work needs the network, move that step into a host action.
- Do not launch apps, start interactive sessions, or leave long-running
  foreground processes unless asked. Avoid full cache wipes unless everything
  else is ruled out.
- Someone sits at the machine's own display. Before running anything that
  shows on it (the seat lane, `collider run`), read what it draws. Nothing
  shown there may flash: content that changes every frame changes by
  little, at nearly the same brightness.
- When debugging, read the newest logs first, add diagnostics before guessing,
  and make at most one speculative fix without evidence.
- Work through tasks without stopping to check in; ask only about genuine
  design forks, destructive actions, or blockers. A goal is complete when every
  check you can run passes and only the user's own validation remains; say so.
- Submodules are detached. Patch one by repointing it at a `bitmeadowhq` fork of
  its upstream and pushing there. The fork carries the change: never open a
  pull request on a third-party repository.

## Documentation and plans

- Group repository documents by owning domain under `docs/`, with at most
  one subdomain. Keep architecture, plans and qualification together. Use
  globally unique `kebab-case.md` filenames and stable paths across status
  changes. [docs/README.md](docs/README.md) owns the inventory and execution
  order. Package READMEs, this guide and skills stay beside what they describe.
  Update every reference when moving a document. Use relative inline links
  and run `tools/check-hygiene.sh docs` to check paths, headings, inventory,
  naming and opening plan statuses.
- Write documents directly: invariant first, direct voice, the ideal solution
  without hedging. Plans use strictly sequential phases and technical ordering
  ("lands with", "as part of phase N"), never git or release mechanics.
- Every plan states a status (`active`, `deferred`, `complete`, or
  `superseded by <document>`), updated in the same change that starts,
  finishes, or changes a phase. A completed phase records the achieved state
  and brief gate evidence. When a plan closes, preserve durable rules in
  the owning architecture or contract, move repeatable checks and open
  evidence to qualification documents, update every reference and delete
  the retired plan. Preserve historical detail through repository history.
- Keep product strategy separate from implementation status. Maintain
  qualification procedures while the capability is supported. Keep
  research only while it informs a decision or diagnosis. Record the
  observation, context and reopening condition.
- At phase boundaries and during documentation reviews, check the index
  against the actual files, verify local links and headings, reconcile
  active and deferred entries, and check for duplicated ownership and
  stale prerequisites. Check affected downstream references when known.
- After an architectural change, re-check later phases against the code and
  rewrite or delete stale ones before continuing.
