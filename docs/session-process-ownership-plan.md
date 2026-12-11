# Session process ownership plan

Status: active. Phase 1 is next.

## Invariant

A session owns its processes through cgroups. `nucleus session` runs in a
systemd scope delegated to it, and every process it starts lives in a leaf of
that scope named for its role: the session bus, the compositor and what the
compositor starts, the shell, and one leaf per application. Ending a role or
the session kills its cgroup with `cgroup.kill` and waits for the cgroup to
empty. Nothing finds a session's processes by searching for them: no process
groups, no `/proc` scans, no environment markers. A test owns the session it
starts the same way, through the cgroup the session reports.

## State today

- **The supervisor** starts the bus, the compositor, and the shell with
  `posix_spawnp` in new process groups, opens a pidfd afterwards, and ends a
  child with `kill(-pgid)`. A process that leaves its group (a daemon, a
  `setsid` helper) escapes it.
- **Applications** are children of the shell: `DesktopProcessLauncher`
  starts each with Foundation's `Process`. A shell relaunch orphans them or
  takes them down with the shell's group, depending on which signal reaches
  them.
- **Xwayland** is the compositor's child, ended by pid.
- **The test harness** finds a session's leftover processes by scanning every
  process's environment in `/proc` for the session's ID and kills each match.
  Collider's sandbox shares the machine's process namespace, so a test sees
  and can signal every process the developer owns. Twice, at the moment a
  KMS-tier test stopped its session, `snapd-desktop-integration` and the
  developer's Claude Code process died by `SIGKILL` (21:39:17 and 23:56:17 on
  2026-12-10, each within 25 ms of the test removing its vkms display). The
  harness now kills only its own descendants and reports any other match;
  that guard is the stopgap this plan replaces.

## Phase 1: The session's delegated scope

- At startup `nucleus session` asks the user's systemd manager, over the
  user bus with sd-bus, for a transient scope
  `nucleus-session-<id>.scope` with `Delegate=yes`, passing its own process
  as `PIDFDs` so the request is exact across PID namespaces, and waits for the
  job to finish. Without a user manager or a cgroup v2 hierarchy the session
  fails at startup with a typed reason; both are hard requirements.
- Inside the scope the supervisor creates the leaves `supervisor`, `bus`,
  `compositor`, and `shell`, and moves itself into `supervisor` (cgroup v2
  allows processes only in leaves).
- The supervisor starts each child with `pidfd_spawnp` and
  `posix_spawnattr_setcgroup_np` (`CLONE_INTO_CGROUP`), straight into its
  leaf, and supervises it through the pidfd the spawn returns. Process groups
  leave the supervisor; `SessionBus` spawns the bus the same way.
- Ending a role writes `1` to its leaf's `cgroup.kill` and waits for
  `cgroup.events` to report `populated 0`, so a compositor relaunch also ends
  the Xwayland and helpers the old compositor started. Ending the session
  kills every leaf, removes them, and exits; systemd collects the scope.
- The supervisor's status file records the scope's cgroup path.

Gate: session tests show every process of a running session, including a
double-forked helper the compositor starts, inside the session's scope; a
compositor relaunch leaves no process from the old compositor's leaf; and a
session that ends leaves no process and no cgroup.

## Phase 2: Applications in their own leaves

- The session launches applications. The shell asks over its session
  channel, and the control socket gains a `launch` request (executable,
  arguments, environment additions, and an optional log file), which
  `nucleus msg launch` exposes. Each application starts in its own leaf,
  `apps/<app-id>-<serial>`, with the session's application environment, and
  the reply carries its process ID and leaf.
- `DesktopProcessLauncher` stops spawning: a shell relaunch leaves every
  application running, and ending the session ends them with it.
- The `windows` observation reports the leaf of each window's client where
  the client's credentials name a process in the session's scope.

Gate: an application launched through the shell and one launched through
`nucleus msg launch` each run in their own leaf; killing the shell leaves both
running and their windows mapped; ending the session ends both.

## Phase 3: Tests own sessions by cgroup

- `TestSession` reads the scope from the status file, launches clients such
  as kitty through `launch`, and stops the session by signalling the
  supervisor and waiting for the scope to disappear. A scope that outlives
  its supervisor is killed with `cgroup.kill` and fails the test. The `/proc`
  environment scan, `processes(ofSession:)`, and the descendant guard are
  deleted; `processID(of:)` reads the role's leaf.
- Collider runs test actions in their own PID namespace (`--unshare-pid`
  with a fresh `/proc`), so a test cannot signal a process it did not start.
  The session's scope request passes a pidfd, which is valid across the
  namespace.

Gate: the KMS and seat lanes pass with no process lookup outside the session's
scope; a test that signals a process outside its namespace gets `ESRCH`.

## Phase 4: Record the contract

The scope, its leaves, and the kill-by-cgroup rule move into the session
section of [the runtime architecture](nucleus-runtime-architecture.md), and
the harness's ownership rule into the native session testing plan's contract
record. This plan is then complete.
