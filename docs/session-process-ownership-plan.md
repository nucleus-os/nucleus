# Session process ownership plan

Status: complete. Its rules live in
[the runtime architecture](nucleus-runtime-architecture.md#session-processes)
and [the session contract](nucleus-session-contract.md).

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
- **Not delegated: it launches the session.** It asks the user manager, on
  the manager's private socket at `/run/user/<uid>/systemd/private`, to start
  the transient service `nucleus-session-<id>.service` in `session.slice`
  with `Delegate=yes` and `KillMode=mixed`, carrying its environment, standard
  output, and standard error, and running `nucleus session` again. The
  manager answers a process outside its tree, as a VT login's or a system
  service's is, with `NoUnitForPID`, which also means launch. It waits for the
  unit to finish, stops the unit when it is signalled, and exits with the
  unit's status: 0 for a unit that ended inactive or was collected, its
  exit's status for one that failed, which it then resets. The manager cannot
  hold a reference for a connection on its private socket (`AddRef` needs a
  bus name to watch), so a failed unit stays loaded until that reset, and the
  launcher resets a failed unit of its own name before it starts. A greeter, a VT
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

Gate evidence: the seat tier's `aVTLoginRunsTheSessionInADelegatedUnitOnItsLogindSession`
finds a VT login's session in its own `nucleus-session-*.service` in
`session.slice`, its roles in their leaves, and the compositor's
`XDG_SESSION_ID` the login's logind session.

## Phase 2: Applications as units

Landed. The supervisor's `ApplicationLauncher` starts each application as
the transient service `app-nucleus-<name>@<random>.service` in
`app-graphical.slice`, the name systemd's desktop conventions define and the
desktop portals read an application's identity from; `<name>` is the
application ID, or the executable's name, escaped as systemd escapes a unit
name's part. The user manager starts it with `Type=exec` and
`ExitType=cgroup`, so a launcher that forks the application and exits leaves
it running, `CollectMode=inactive-or-failed`, and `PartOf=` and `After=` the
unit that contains the session. The supervisor also stops every application
it launched before it ends the compositor, because a test's session shares
its containing unit with the test.

- The control socket's `launch` request carries the command, environment
  additions, an optional application ID, and an optional log file, and
  answers once the start job finishes with the unit's name and the main
  process's ID. `nucleus msg launch` exposes it. The executable resolves on
  the session's `PATH` before the unit starts, so a missing one fails the
  request.
- An application's environment is the session's, with the compositor's X11
  display as `DISPLAY` (the compositor's readiness now carries the display
  number), the user's login shell as `SHELL`, and none of the variables the
  manager gives its own units.
- The shell's `DesktopProcessLauncher` sends `launch` over the control socket
  and stops spawning: a shell relaunch leaves every application running.
- The `windows` request reports each window client's unit.
- `TestSession` launches clients such as kitty through `launch`, and its
  `stop` requires every client it launched to end with the session.

Gate evidence: `NucleusLinuxSessionTests` launches through `nucleus msg
launch` into its own unit, with the session's environment, its output in the
named log, and the session's end ending it, and a missing executable fails.
The KMS lane's supervision test launches one kitty through the shell's key
binding and one through `launch`: each runs in its own `app-nucleus-kitty@`
unit, both keep running with their windows through a shell kill, and both end
with the session. Every kitty in the KMS suites now runs this way, and the
seat tier's run of the supervision test passes the same way.

Gate: an application launched through the shell and one launched through
`nucleus msg launch` each run in their own unit; killing the shell leaves both
running and their windows mapped; ending the session ends both.

## Phase 3: Tests signal only what they own

A PID namespace around a test would hide every application from it: the
session launches applications as units of the user's manager, outside any
namespace a test creates, so a compositor inside one would see each client's
peer process as 0 and report no process or unit for its windows, unlike a
real session. Tests instead signal only through identities they verified:

- `TestSession.signal(_:_:)` opens a pidfd for the session's process, checks
  after opening it that the process runs in the session's cgroup, and signals
  through the pidfd. A process ID that went stale, or names someone else's
  process, fails the test without a signal.
- Session tests end the compositor and the shell through it; a test sends no
  signal by process ID.
- The harness's own supervisor child is signalled only while unreaped, so its
  ID cannot be reused.

Gate: the KMS lane's supervision tests end the shell and the compositor
through `signal`, and pass.

Gate evidence: the KMS and seat lanes' supervision tests end both roles
through `signal` and pass.

## Phase 4: Record the contract

Complete. The runtime architecture's session processes state the launcher,
the delegated cgroup and its leaves, the application units, the
kill-by-cgroup rule, and the harness's rule that it signals only what it
verified the session owns.
