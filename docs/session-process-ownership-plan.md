# Session process ownership plan

Status: active. Phase 1 is in progress: the launcher, the delegated cgroup
and its leaves, Collider's delegated test units, and the harness's ownership
by cgroup have landed; its gate's seat-tier check, a session started through
the launcher taking its seat through `XDG_SESSION_ID`, remains.

## Invariant

A session owns its processes through cgroups, under the user's systemd
manager and its desktop conventions. The supervisor runs in a cgroup delegated
to it and gives every role a leaf of its own: the session bus, the compositor
and what the compositor starts, and the shell. Applications run as units of
their own in the user manager's `app-graphical.slice`, bound to the session.
Ending a role or the session kills its cgroup with `cgroup.kill` and waits for
the cgroup to empty. Nothing finds a session's processes by searching for
them: no process groups, no `/proc` scans, no environment markers. A test owns
the session it starts the same way, through the cgroup the session reports.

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

## Phase 1: Sessions in delegated cgroups

- The user manager can only adopt a process that already runs under
  `user@.service`. A greeter's or a VT login's process lives in logind's
  session scope, which root owns, so the session cannot ask for a scope around
  itself. At startup `nucleus session` asks the user manager, over the user
  bus with sd-bus, for the unit that contains it (`GetUnitByPID`) and whether
  that unit is delegated.
- **Delegated: it supervises in place.** It creates `nucleus-session-<id>`
  under its own cgroup with the leaves `supervisor`, `bus`, `compositor`, and
  `shell`, and moves itself into `supervisor`. Its own unit and a test's unit
  both reach this path.
- **Not delegated: it launches the session.** It asks the user manager to
  start the transient service `nucleus-session-<id>.service` in
  `session.slice` with `Delegate=yes`, `KillMode=mixed`, and `AddRef=yes`,
  carrying its environment, standard output, and standard error, and running
  `nucleus session` again. It waits for the unit to finish, stops the unit
  when it is signalled, and exits with the unit's status. A greeter, a VT
  login, the seat tier's test unit, and `collider run` all take this path. The
  compositor reaches the login's logind session through `XDG_SESSION_ID`,
  which libseat honors, so `TakeControl` works from the unit. A supervisor in
  a `nucleus-session-*` unit that is not delegated fails with a typed reason
  instead of launching again. `nucleus@.service` is deleted: the launcher's
  transient unit replaces it.
- Without a user manager or a cgroup v2 hierarchy the session fails at
  startup with a typed reason; both are hard requirements.
- The supervisor starts each child with `pidfd_spawnp` and
  `posix_spawnattr_setcgroup_np` (`CLONE_INTO_CGROUP`), straight into its
  leaf, and supervises it through the pidfd the spawn returns. Process groups
  leave the supervisor; `SessionBus` spawns the bus the same way.
- Ending a role signals its process through the pidfd, waits out its grace
  period, writes `1` to its leaf's `cgroup.kill`, and waits for
  `cgroup.events` to report `populated 0`. A compositor relaunch therefore
  also ends the Xwayland and helpers the old compositor started. Ending the
  session kills and removes every leaf, then removes its own cgroup as it
  exits.
- The status file records the session's cgroup path.
- Collider runs the test actions of suites whose tests start sessions in a
  delegated user unit: `systemd-run --user --wait --pipe` with
  `Delegate=yes` around the sandboxed command, which keeps the sandbox and
  its exit status. Those sessions supervise in place, inside the test's
  sandbox. The session suites declare this. Hosted CI enables lingering for
  its runner's user, so a user manager runs there.
- `TestSession` reads the session's cgroup from the status file and owns the
  session through it. A cgroup that outlives its supervisor is killed with
  `cgroup.kill` and fails the test. The `/proc` environment scan,
  `processes(ofSession:)`, and the descendant guard are deleted.

Gate: session tests show every process of a running session, including a
double-forked helper the compositor starts, inside the session's cgroup; a
compositor relaunch leaves no process in the old compositor's leaf; a session
that ends leaves no process and no cgroup; and a seat-tier session starts
through the launcher and takes its seat through `XDG_SESSION_ID`.

## Phase 2: Applications as units

- The session launches applications as transient services
  `app-nucleus-<app-id>@<random>.service` in `app-graphical.slice`, the name
  systemd's desktop conventions define and the desktop portals read an
  application's identity from. The user manager starts them, so no
  application runs before it is in its unit, and each is `PartOf=` and
  `After=` the unit that contains the session, which ends them with it.
- The shell asks over its session channel, and the control socket gains a
  `launch` request (executable, arguments, environment additions, and an
  optional log file), which `nucleus msg launch` exposes. The reply carries
  the unit's name and its process ID.
- `DesktopProcessLauncher` stops spawning: a shell relaunch leaves every
  application running.
- The `windows` observation reports the unit of each window's client.

Gate: an application launched through the shell and one launched through
`nucleus msg launch` each run in their own unit; killing the shell leaves both
running and their windows mapped; ending the session ends both.

## Phase 3: Tests in their own process namespace

- Collider runs test actions in their own PID namespace (`--unshare-pid`
  with a fresh `/proc`), so a test cannot see or signal a process it did not
  start.
- `TestSession` launches clients such as kitty through `launch`, and reads a
  role's process from its leaf.

Gate: the KMS and seat lanes pass with no process lookup outside the
session's cgroup and units; a test that signals a process outside its
namespace gets `ESRCH`.

## Phase 4: Record the contract

The launcher, the delegated cgroup, its leaves, the application units, and
the kill-by-cgroup rule move into the session
section of [the runtime architecture](nucleus-runtime-architecture.md), and
the harness's ownership rule into the native session testing plan's contract
record. This plan is then complete.
