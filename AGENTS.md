# Nucleus Agent Guide

Nucleus is a Swift 6.4 monorepo: a portable render and UI core, a React Native
platform, a Wayland/DRM compositor and desktop shell, a real-time 3D engine, and
Collider, the tool that builds, tests, and ships them. Before changing an area,
read the document that owns it; [docs/README.md](docs/README.md) lists them all,
and [the runtime architecture](docs/nucleus-runtime-architecture.md) and
[Collider's architecture](docs/collider-architecture.md) are the starting points.

## Repository map

- `core/`: the render and UI core (`Nucleus`, NucleusUI) and the app hosts.
- `react-native/`: the React Native platform, Hermes, and Fabric; a Bun workspace.
- `compositor/`, `shell/`, `session/`, `config/`, `platform-linux/`: the Linux desktop.
- `engine/`: the real-time 3D engine (`NucleusEngine`).
- `collider/`, `collider/engine/`: the build tool, two Swift packages.
- `swift-sdk/`: the pinned Swift toolchain and the Linux host's build inputs.
- `integration-tests/`: fixtures that consume Nucleus as a third party would.
- `sdk-package/`: what the published `nucleus-sdk` package carries at its
  root, including its agent skill.
- Samples live in the separate public `nucleus-os/samples` repository and use
  Nucleus only through the published SDK; CI builds them against each new
  version.
- `docs/`: every architecture, contract, plan, and research document.

## Engineering posture

- Build the ideal long-term design. No compatibility shims, parallel old paths,
  feature flags, or deprecated wrappers: delete a replaced API and fix every
  caller in the same change, along with any dead code that falls out.
- Hard-require modern platform features (Vulkan, kernel, toolchain) where they
  fit; failing clearly when one is missing is correct.
- Follow macOS patterns for compositor work and iOS patterns for React Native
  libraries, then account for Linux constraints.
- Internal contracts whose producer and consumer ship from the same build carry
  no version fields and no magic bytes. Add either only for a concrete need you
  state beside it: independently deployed endpoints, or a parser that must
  resynchronize or tell formats apart. Persisted state migrates once or resets.
- Swift visibility follows the consumer: `public` only for the supported
  external products (`Nucleus`, `NucleusDesktop`, `NucleusEngine`,
  `NucleusReactRuntime`, `NucleusFoundation`, `NucleusSessionProtocol`),
  `package` for first-party cross-module API, `internal` or narrower otherwise.
  Facades re-export with `@_exported import`. No SPI for tests or first-party
  code.
- New or changed `public` API carries a doc comment in the same change: it is
  the SDK's published documentation. Update the SDK skill in the same change
  when it alters what the skill teaches.
- React 19 with the React Compiler: no `useMemo`, `useCallback`, or similar.
  Never patch vendored React Native; patch dependencies with `bun patch`.
- Scope work by files, dependencies, and risk. Never give wall-clock estimates.

## Working in the repository

- The user edits concurrently. Never revert changes you did not make.
- Commit and push on the current branch, `main` included; branch only when
  asked. Rebase unpublished commits onto an advanced upstream.
- Build and test only through the `collider` command; the `collider` skill
  documents it. The exception is Collider's own host code: run
  `swift test --package-path collider` and
  `swift test --package-path collider/engine`, both, before claiming those
  tests pass. Never invoke the built Collider executable or `tools/host-env.sh`
  directly. Each host builds its own role (macOS, or Linux x86_64 with
  Android) and fetches the other role's tasks from CI's attested product
  store; [CI architecture](docs/ci-architecture.md) defines both.
- Protected-main CI runs the full graph on every pushed revision that changes
  more than Markdown. A Markdown-only push starts no run and supersedes none;
  the run for the last source-changing revision stands. Keep local runs to
  what you changed, push, read the CI result for that revision, and say which
  tests you ran locally and which are left to CI. A filtered run never counts
  as the full gate.
- Every clone sets `git config core.hooksPath tools/git-hooks`. Its pre-push
  hook runs `tools/check-hygiene.sh --changes` over what the push sends; CI
  runs the same checks over the whole tree (Swift formatting, the Collider
  skill against Collider's command grammar, the React Native workspace's
  Prettier, ESLint, and `tsc`, and `shellcheck`). `--fix` rewrites what is
  mechanical, regenerating the skill. Never bypass the hook with
  `--no-verify` to push a failure. Keep repository-wide reformatting out of
  functional changes.
- Test behavior and runtime contracts, never source shape or whether a
  declaration exists.
- Containers never reach external networks: acquisition runs on the host first.
  If container work needs the network, move that step into a host action.
- Do not launch apps, start interactive sessions, or leave long-running
  foreground processes unless asked. Avoid full cache wipes unless everything
  else is ruled out.
- When debugging, read the newest logs first, add diagnostics before guessing,
  and make at most one speculative fix without evidence.
- Work through tasks without stopping to check in; ask only about genuine
  design forks, destructive actions, or blockers. A goal is complete when every
  check you can run passes and only the user's own validation remains; say so.
- Submodules are detached. Patch one by repointing it at a `nucleus-os` fork of
  its upstream and pushing there.

## Documentation and plans

- Every repository document lives directly in root `docs/` under a unique
  `kebab-case.md` name, and [docs/README.md](docs/README.md) is its inventory and
  execution order. Package `README.md` files, this guide, and skills stay beside
  what they describe. Moving or renaming a document updates every reference to
  it.
- Write documents directly: invariant first, direct voice, the ideal solution
  without hedging. Plans use strictly sequential phases and technical ordering
  ("lands with", "as part of phase N"), never git or release mechanics.
- Every plan states a status (`active`, `deferred`, `complete`, or
  `superseded by <document>`), updated in the same change that starts,
  finishes, or changes a phase. A completed phase records the achieved state
  and brief gate evidence, not a journal. Completed plans leave the execution
  order; their durable rules move into architecture documents.
- After an architectural change, re-check later phases against the code and
  rewrite or delete stale ones before continuing.
