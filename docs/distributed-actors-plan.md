# Distributed actors plan

Status: active. Phase 1 is next.

## Invariant

Swift distributed actors carry every conversation between two trusted Nucleus
processes that are Swift on both sides and ship from one build. On Linux that
is the session plane: the supervisor, the compositor, the shell, the
configuration service, the control service, and the `nucleus msg` client. A
conversation is a `@Resolvable` protocol of `distributed func`s. Each process
calls its peer through that protocol, and no hand-written request enum,
envelope, codec, or routing switch exists beside it.

- **One actor system over the existing transport.** `PacketActorSystem` carries
  calls over a `PacketConnection`, one call or one reply per `SOCK_SEQPACKET`
  packet, within the connection's packet and descriptor limits. Arguments and
  results are `Codable`. An `OwnedFileDescriptor` argument travels in the
  packet's `SCM_RIGHTS` descriptors, and its encoded form is its index there,
  so an endpoint or buffer is an ordinary argument.
- **A connection is a capability.** Each connection is its own actor system
  instance, and an actor belongs to the connection whose system created it.
  A connection exposes one root actor, which its peer resolves without
  discovery; actors passed as arguments on it become reachable on it, and
  nothing else does. The supervisor still grants authority by handing out an
  endpoint, never by user ID.
- **Calls start in order.** A process sends to a peer from one task, so its
  calls leave in the order it makes them. The receiving system reads each
  connection from a read source on the main queue and starts each call with
  `Task.immediate`, so calls from one connection start in arrival order. Host
  actors run on the main actor's executor, so a call reaches the
  `@MainActor` runtime it drives with `MainActor.assumeIsolated` and no hop.
- **Failure is per connection.** When a peer exits or its connection fails,
  every pending call on that connection throws, and the process revokes what
  the connection held, as it does today. A call to a target the peer lacks, an
  argument that fails to decode, or an argument the host refuses fails with an
  error that names it, and the host then revokes the connection.
- **Cancellation crosses.** Cancelling a caller's task cancels the target's
  task.
- **No versions.** A call is addressed by the mangled name of its target, so
  a peer from another build fails any call whose signature changed, naming
  the target. Session interfaces carry no protocol version, magic, or version
  check.
- **Lifetimes are explicit.** Dropping a resolved remote reference tells the
  host nothing: an actor system's `resignID` runs only when a local actor
  deinitializes. An actor a peer holds lives as long as its connection, or
  until an explicit call on the interface releases it.
- **Records stay records.** The inherited `SessionConfiguration` descriptor
  and the one-shot readiness pipe each carry one value once. They are not
  conversations, and they keep their own formats.

The actor system and the session interfaces are `package` declarations: only
first-party processes speak them.

### Boundaries that keep their own mechanism

A distributed call comes from Swift code that links the interface and waits
for a reply, and the peer finds its target by Swift symbol name. Every other
process boundary has a caller that is not Swift, traffic that does not wait
for replies, or a peer that ships on its own schedule, so it keeps the
mechanism its owning document defines.

| Boundary | Mechanism | Why distributed actors do not fit |
|---|---|---|
| Engine inspector channel: commands and editor remote bindings | Nitro specs and Nitrogen's remote proxy, Phase 4 of the [Nitro plan](nitro-plan.md) | Callers are JavaScript in the editor's Hermes runtime, the `nucleus` CLI, MCP, and the editor palette, which call commands by name from a generated table. A Swift mangled name cannot be listed or called by a stable name, and a `distributed func` beside the spec would declare the same call twice. The editor's own Swift code reaches the runtime through the same generated surface. |
| Editor viewport frames, input, and camera | Shared texture and fence, and streams on the inspector channel, Phase 5 of the [projects and editor plan](nucleus-engine-projects-and-editor-plan.md) | Per-frame streams, not calls that wait for replies. |
| Game clients, game servers, and zone servers | The engine's networking plan, when written | Clients are untrusted, and gameplay networking replicates inputs and state rather than making reliable calls. Calls between trusted zone servers are that plan's decision. |
| Asset forge | Versioned gRPC model-server protocol and HTTP API, in the [asset forge plan](nucleus-engine-asset-forge-plan.md) | Model servers are Python, and the forge and its clients deploy independently. |
| `nucleus mcp` | Model Context Protocol | An external protocol. |
| Collider UI | Collider's JSON observation output, in the [Collider UI plan](collider-ui-plan.md) | That plan has no daemon and no private protocol. |
| Third-party shells | Wayland protocols, in the [shell-agnostic compositor](shell-agnostic-compositor-architecture.md) | The compositor has no private shell protocol. |

## Decisions

- **`Codable` is the serialization requirement.** The existing payload types
  (`BindAction`, the configuration projections, `RenderServerOutputSnapshot`)
  cross unchanged. Descriptors ride beside the encoded bytes through the
  system's coder context, so no Nucleus serialization protocol is needed.
- **Nucleus owns the actor system.** `apple/swift-distributed-actors` is a
  networked cluster with membership and failure detection over TCP, which no
  session boundary needs. The session plane needs descriptor passing, a
  capability per connection, and main-actor delivery, and only a system of
  its own provides all three.
- **Clients link only the protocol.** `@Resolvable` generates the client stub,
  so the shell links the compositor's interface and not its implementation.
- **Every process enters the main actor through `LinuxMainRunLoop`.** The
  compositor, the shell, and the control service already do. The
  configuration service and the supervisor replace their `poll` loops with
  run-loop sources when their channels move, as the
  [Linux application host plan](linux-app-host-plan.md) requires of every
  process that runs the main actor.

## Phase 1 — Build the actor system

`ipc/actors` holds `NucleusIPCActors`, with `PacketActorSystem` over
`NucleusIPCTransport`. The system matches replies to calls, starts calls in
arrival order, scopes actors to their connection, carries descriptor
arguments, sends cancellation across the connection, and fails pending calls
when the connection ends.

Gate: on the Linux test lanes, over `PacketConnection.socketPair()` and
between two processes:

- a test interface round-trips every argument shape the session interfaces
  use, including two descriptors in one call that arrive open and owned;
- 1,000 calls issued from one task start on the main actor in issue order;
- killing the peer mid-call throws on every pending call;
- cancelling a caller cancels the target's task;
- resolving an actor the connection does not expose, calling an unknown
  target, and sending an argument that fails to decode each revoke the
  connection;
- a remote reference the client drops leaves the host actor alive until the
  connection closes.

## Phase 2 — Move the shell policy channel

The compositor's `ShellPolicyHost` takes `setCursorTheme` and
`selectWindowMenuItem`. The shell's `ShellPolicyClient` takes `ready`,
`actionAccepted`, and `windowMenuOffered`, called from one publishing task in
the compositor. The compositor's checks stay in the host's methods: the theme
name bound, and the rule that only the window menu offered last can be
selected. `ShellPolicyRequest`, `ShellPolicyPublication`, their kind enums,
and `ShellPolicyChannel` are deleted. The supervisor still hands the
compositor each shell generation's endpoints through
`ShellPolicyAttachmentChannel` until Phase 5.

This phase decides the plan. Gate: the shell policy and supervisor acceptance
tests pass with unchanged behavior, rewritten against the actor interfaces
where they exercised the deleted codec; a shell that calls an unknown target,
or selects a menu it was not offered, is revoked as it is today; and two
measurements hold, with their line counts recorded here:

- the shell policy channel's protocol and handling code, across the session
  protocol, the compositor, and the shell, is smaller than before;
- `NucleusIPCActors` is smaller than the envelopes, codecs, channel classes,
  and routing that Phases 3 through 5 delete.

If either fails, this phase does not land: `NucleusIPCActors` is deleted, the
measurements and the decision move into the
[runtime architecture](nucleus-runtime-architecture.md), and this plan is
complete.

## Phase 3 — Move configuration and render-server control

- **Configuration.** The configuration service's root actor takes
  `subscribe(role:subscriber:)`, whose subscriber is the client's actor. The
  service calls each publication on the subscriber, and the call returns
  when the subscriber has applied the generation: the return is the
  acknowledgement, and a thrown error is the rejection. On the control
  service's connection, the root actor also takes validate, replace, and
  export as calls that return their results. A restarted configuration
  service publishes a fresh epoch over new connections, as today.
- **Render-server control.** The compositor's root actor on the control
  service's connection takes the requests of `RenderServerControlRequest` as
  calls that return their results. Its publications are calls on the control
  service's actor.

`SessionProtocolVersion`, `ConfigurationSubscriptionEnvelope`,
`ConfigurationSubscriptionCodec`, `OwnerControlCodec`, the render-server
control envelopes, `ConfigurationClientChannel`, and
`RenderServerControlChannel` are deleted. The
`SessionConfiguration` descriptor drops its legacy magic and version fields,
as the [session contract](nucleus-session-contract.md) requires.

Gate: the configuration service, control service, and supervisor acceptance
tests pass with unchanged behavior; an invalid reload preserves the last valid
generation and reaches every subscriber as diagnostics; restarting the
configuration service delivers a fresh epoch to every subscriber; and a
subscriber that throws on a publication leaves its last applied generation in
place.

## Phase 4 — Move the control client

`nucleus msg` resolves the control service's root actor over its filesystem
socket, which still accepts only the user's own user ID. `ControlRequest`,
`ControlResponse`, their envelopes, `ControlProtocolVersion`, and
`ControlRouting` are deleted. A call that needs elevation takes the elevated
capability as a descriptor argument, and the service compares it with its own
as it does today; the shell makes those calls with the capability the
supervisor gave it. The command's arguments, output, and exit codes, which
scripts depend on, do not change. An installed client from a
newer build than the running session keeps working for every call whose
signature is unchanged; a call whose target the session lacks reports that
the running session is from another build and must be restarted.

Gate: every `nucleus msg` subcommand produces byte-identical output and exit
codes against a running control service; an elevated call without the
capability, or with another descriptor, is refused as it is today; and a call
to a target the service lacks prints the restart message and exits non-zero.

## Phase 5 — Move the supervisor's attachments

The supervisor enters the main actor through `LinuxMainRunLoop`, and its
`poll` loops become run-loop sources. Its attachments become calls on each
child's attachment actor that carry the replacement endpoints as descriptor
arguments: the shell generation's policy and Wayland
endpoints to the compositor, and the configuration and control endpoints to
their services. `SupervisorAttachmentChannel`, `ShellPolicyAttachmentChannel`,
and their packet formats are deleted. The readiness pipe is unchanged.

Gate: the supervisor acceptance tests pass with unchanged behavior: bounded
startup ordered by typed readiness, a required child's exit retiring the
session, a shell relaunch attaching a fresh policy generation, a
configuration service restart re-attaching its subscribers, and shutdown
from optional services to shell to compositor.
