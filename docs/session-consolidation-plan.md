# Session consolidation plan

Status: active. Phase 4 is next.

## Invariant

A Nucleus session is three long-running processes and one short-lived helper,
and every process boundary buys privilege separation, fault isolation that a
restart can use, a different lifetime, or a part a third party replaces. A
boundary that only separates responsibilities is a module boundary instead.

| Executable | Lifetime | Owns |
|---|---|---|
| `nucleus` | `nucleus session` runs for the whole session; `nucleus msg` runs once | The session: its environment, private bus, children, readiness, the user's configuration, and the control socket. `nucleus msg` is the control client. |
| `NucleusCompositor` | The session, relaunched by `nucleus session` | DRM, Wayland, and the desktop model |
| `NucleusShell` | Relaunched by `nucleus session` | The bar, launcher, notifications, and lock screen |
| `NucleusShellPamHelper` | One authentication | PAM, whose modules are arbitrary system code |

- **The compositor is apart from everything else.** It holds DRM master, and
  every client dies with it, so it never parses configuration, manages
  processes, or serves the control socket.
- **The shell is apart from the compositor.** The compositor is
  shell-agnostic, and a third-party shell replaces the first-party one over
  Wayland alone.
- **The session process is the root.** It outlives both children, so it can
  relaunch either. It already holds a connection to each, so it serves their
  configuration and the control socket itself, with no broker process and no
  attachment protocol between processes it owns.
- **The PAM helper is apart from the shell.** A PAM module that hangs or
  crashes ends one authentication, never the shell holding the lock screen.
- **Relaunch is bounded.** The shell relaunches while the compositor keeps
  every client; the compositor relaunches with a fresh shell. A child that
  exits again within its relaunch window ends the session with a typed
  failure instead of looping. The `ext-session-lock` protocol keeps the
  screen locked while a relaunched shell reconnects.

## State today

`nucleus-session`, a 374-line Bash launcher, builds the environment and runs
`NucleusSessionSupervisor` under `dbus-run-session`. The supervisor hosts the
session's configuration (Phase 2) and its control socket (Phase 3), and
starts two children: the compositor and the shell. It relaunches the shell
when the shell exits and the compositor and shell when the compositor exits,
and ends the session when either exits again within its relaunch window
(Phase 1). `nucleus` is its own executable, `NucleusControlCLI`, and
`nucleus-session-validate` is a second Bash script beside the launcher. The
shell starts `NucleusShellPamHelper` for each authentication.

## Phase 1 — Run the supervisor on the main run loop (complete)

Achieved:

- **Main run loop.** The supervisor enters the main actor through
  `LinuxMainRunLoop`, and one wait on its `LinuxHostReactor` covers the
  signal descriptor, the readiness channel being awaited, and each child's
  pidfd. Its `poll` loops and `SIGCHLD` handling are deleted. A child owns
  its pidfd and reaps itself once; each child's reactor tokens are unique to
  it, so a reused descriptor number never matches a stale registration. A
  child's readiness is read before its exit, since it was sent first.
- **Bounded relaunch.** A shell or compositor that exits again within ten
  seconds of its last relaunch, including during the relaunch that replaced
  it, ends the session with `shellExitedRepeatedly` or
  `compositorExitedRepeatedly`. Those reasons replace the never-produced
  `shellExitedAfterReady` and `compositorExitedAfterReady`.

Gate evidence: every supervisor acceptance test passes unchanged: startup
ordered by typed readiness, its deadline, malformed readiness, shell and
compositor relaunch, the configuration service's restart, and shutdown on a
signal. `aChildThatExitsAfterEveryStartEndsTheSession` starts a shell, and a
compositor, that exit right after every start: each is started twice and the
session ends with its typed reason. With a zero-length window both cases
fail.

## Phase 2 — Own the configuration in the session process (complete)

Achieved:

- **Hosted configuration.** `SessionConfigurationHost` in the
  `NucleusConfigService` library owns the active generation, the watch on
  the configuration document, and an endpoint for each of the compositor's,
  the shell's, and the control service's channels. It has no loop of its
  own: the supervisor merges its interests into the one reactor wait it
  already runs and hands it every event, and waits no longer than the host's
  watch retry while the document's directory cannot be watched. Request
  handling is the service's, unchanged.
- **Relaunch.** A relaunched compositor or shell gets a new channel that
  the supervisor attaches to the host directly, replacing and closing its
  predecessor's, and the new process subscribes to the current generation.
- **Deleted.** The `NucleusConfigServiceExecutable` and its process loop,
  the `configService` role, its readiness milestone, its five failure
  reasons and its relaunch path, the three configuration roles of
  `SupervisorAttachmentChannel` and the control service's handling of them,
  and the `--config-service` argument.

Gate evidence: `NucleusConfigServiceTests` and every supervisor acceptance
test pass, with the configuration document under a fixture
`XDG_CONFIG_HOME` rather than the user's own. The fixture children record
every publication they receive:

- `anEditReachesBothChildrenWithoutARelaunch`: saving the document brings
  both children to generation 2 of the same epoch, with their process IDs
  unchanged.
- `anInvalidEditKeepsTheLastGenerationInBothChildren`: a document that does
  not parse reaches both children as diagnostics naming the last valid
  generation, which stays live in both.
- `relaunchedChildrenReceiveTheCurrentGeneration`: after an edit, a killed
  shell's replacement, and then a killed compositor's replacement and the
  shell relaunched with it, each subscribe to generation 2.

The test for the deleted configuration service's restart is deleted with it.

Plan:

`NucleusConfigService` stays a library, and the supervisor hosts it: it
reads and watches the configuration document as a run-loop source, validates
reloads, and publishes the render-server and shell projections to the
children over the subscription channels it creates for them. A child's
relaunch subscribes its new process to the current generation directly. An
invalid reload keeps the last valid generation and reaches every subscriber
as diagnostics, as today.

`NucleusConfigServiceExecutable`, the `configService` child role and its
relaunch path, the configuration roles of `SupervisorAttachmentChannel`, the
`--config-service` argument, and the `configServiceReady` milestone are
deleted. The control service reaches configuration through the supervisor
until Phase 3.

Gate: `NucleusConfigServiceTests` and the supervisor acceptance tests pass;
an invalid reload preserves the last valid generation in both children; a
relaunched compositor and a relaunched shell each receive the current
generation; and a configuration edit reaches both children without
relaunching either.

## Phase 3 — Serve the control socket from the session process (complete)

Achieved:

- **Hosted control.** `SessionControlHost` in the `NucleusControlService`
  library binds the socket, accepts only the user's own user ID, and owns
  the clients, the compositor's control channel, and the elevated
  capability. It is served from the supervisor's reactor wait beside the
  configuration host and waits no longer than the deadline of the request
  the compositor has not answered. Configuration requests are calls on the
  configuration host, so the control path has no configuration channel at
  all; a relaunched compositor's control channel replaces its predecessor's
  through `attachRenderServer`. `ControlRouting` stays in the library with
  its unit tests, which the supervisor links.
- **Deleted.** `NucleusControlServiceExecutable` and its process loop, the
  `controlService` role, `controlServiceReady` and the five control-service
  failure reasons, the `--control-service` argument, and
  `SupervisorAttachmentChannel` with its attachment roles.

Gate evidence: the supervisor acceptance and control routing tests pass.

- `everyMessageSubcommandKeepsItsOutput` runs every `nucleus msg`
  subcommand, its argument errors, and a reload of a document that does not
  parse against a fixture session, and pins each exit code and output. Its
  complete 655-line transcript, including the full `config` and `binds`
  bodies, is byte-identical between this build and the previous build's
  separate control service.
- `malformedAndUnauthorizedPeersCannotDisruptTheBroker` refuses a
  replacement without a capability and one presenting an unrelated
  descriptor; with the identity comparison broken, the second fails.
- `compositorExitReattachesANewRenderOwner` gets `outputs` answered by the
  relaunched compositor over the same socket.

Plan:

The supervisor binds the control socket, which still accepts only the user's
own user ID, and answers configuration requests itself and render-server
requests over its connection to the compositor. Elevated requests still
present the elevated capability, which the supervisor compares with its own.
`ControlRouting` moves into the supervisor with its tests.

`NucleusControlServiceExecutable`, the `controlService` child role, the
control roles of `SupervisorAttachmentChannel`, the `--control-service`
argument, `controlServiceReady`, and `controlServiceExitedAfterReady` are
deleted, and with them the last use of `SupervisorAttachmentChannel`.

Gate: every `nucleus msg` subcommand produces byte-identical output and exit
codes against a running session; an elevated request without the capability,
or with another descriptor, is refused; and `nucleus msg` against a
relaunched compositor reaches the new process.

## Phase 4 — One `nucleus` executable

`nucleus session` replaces `nucleus-session` and `NucleusSessionSupervisor`:
it validates and constructs the environment the
[session contract](nucleus-session-contract.md) defines, starts the private
session bus as a supervised child instead of under `dbus-run-session`, and
runs the supervisor. `nucleus msg` is `NucleusControlCLI`'s command tree.
`nucleus session --validate` replaces `nucleus-session-validate`. The systemd
unit and the Wayland session entry start `nucleus session`, and `collider run`
installs `nucleus`, `NucleusCompositor`, `NucleusShell`, and
`NucleusShellPamHelper`.

`nucleus-session`, `nucleus-session-validate`, the
`NucleusSessionSupervisor` executable, and `NucleusControlCLI` as a product
are deleted.

Gate: `collider run` starts a session from a virtual terminal and every
verification check of the session contract passes inside a terminal it
launches; the supervisor acceptance tests pass against `nucleus session`;
`nucleus msg` keeps Phase 3's byte-identical output; and the runtime's
`bin` and `libexec` hold the four executables and nothing else from this
plan.

## Later plans

The [distributed actors plan](distributed-actors-plan.md) executes after
this one, over the topology it leaves: its conversations are the shell
policy channel between the compositor and the shell, and the configuration
and control channels between `nucleus session` and each child, with no
service processes and no supervisor attachments.
