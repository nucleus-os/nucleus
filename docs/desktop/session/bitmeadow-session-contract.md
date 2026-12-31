# Nucleus Session Contract

## Invariant

Every process launched by Nucleus must resolve session-scoped Linux
coordinates to the Nucleus session, not to the parent desktop session. The
compositor consumes this environment; `nucomp session` constructs it.

This keeps singleton applications from redirecting a Nucleus launch request to
an already-running parent-session instance before the process ever connects to
Nucleus's Wayland socket.

## Application launch result

The supervisor subscribes to the user manager before starting an
application. It matches `JobRemoved` by the exact start job path and
unit name. Only a completed start with result `done` reports success.
An application that already exited can return PID zero after that
confirmation. A failed start remains a failure even if the manager
has collected the unit before the supervisor can read its properties.

## Required Environment

| Key | Owner | Contract |
| --- | --- | --- |
| `XDG_RUNTIME_DIR` | `nucomp session` | Points at a Nucleus-private runtime directory under the user's runtime root. The compositor places its Wayland socket in this directory. |
| `WAYLAND_DISPLAY` | Compositor | Set after `runtimeListenAuto` chooses the socket name. Nucleus-launched children inherit it. |
| `WAYLAND_SOCKET` | Compositor child handoff only | Unset for normal launched clients unless a privileged protocol child is handed a preconnected fd. |
| `DISPLAY` | XWayland manager | Set only after the XWayland display slot is reserved. |
| `XAUTHORITY` | `nucomp session` | Cleared unless a future XWayland authority file is intentionally generated for the Nucleus session. |
| `DBUS_SESSION_BUS_ADDRESS` | `nucomp session` | Points at the Nucleus-private session bus. Sharing the parent user bus breaks the session-isolation invariant. |
| `AT_SPI_BUS_ADDRESS` | `nucomp session` | Points at the session's accessibility bus, `at-spi-bus` in its runtime directory. The session runs that bus with AT-SPI's own configuration and owns `org.a11y.Bus` and `org.a11y.Status` on its session bus, so the AT-SPI registry and every service the bus activates run inside the session. |
| `DBUS_STARTER_ADDRESS` | `nucomp session` | Cleared for launched children unless a D-Bus activation child specifically needs it. |
| `DBUS_STARTER_BUS_TYPE` | `nucomp session` | Cleared for launched children unless a D-Bus activation child specifically needs it. |
| `XDG_CONFIG_HOME` | `nucomp session` | Points at the Nucleus app config root. |
| `XDG_DATA_HOME` | `nucomp session` | Points at the Nucleus app data root. |
| `XDG_STATE_HOME` | `nucomp session` | Points at the Nucleus app state root. |
| `XDG_CACHE_HOME` | `nucomp session` | Points at the Nucleus app cache root. |
| `GIT_CONFIG_GLOBAL` | `nucomp session` | Preserved when already set. Otherwise points at the live parent global git config when that file exists, preferring `$HOME/.config/git/config` and falling back to `$HOME/.gitconfig`. |
| `PIPEWIRE_RUNTIME_DIR` | `nucomp session` | Cleared first, then set to the parent runtime directory only when the parent PipeWire socket exists. |
| `PIPEWIRE_REMOTE` | `nucomp session` | Cleared first, then set when PipeWire is shared. Existing parent value is preserved; otherwise defaults to `pipewire-0`. |
| `PULSE_SERVER` | `nucomp session` | Cleared first, then set when the parent PulseAudio-compatible socket exists. Existing parent value is preserved; otherwise defaults to the parent runtime socket. |
| `XDG_SESSION_TYPE` | `nucomp session`/compositor | `wayland` for Nucleus compositor sessions. |
| `XDG_CURRENT_DESKTOP` | `nucomp session` | `Nucleus:Wayland`. |
| `XDG_SESSION_DESKTOP` | `nucomp session` | `Nucleus`. |
| `DESKTOP_SESSION` | `nucomp session` | `Nucleus`. |

`NUCLEUS_SESSION_ID` identifies the session instance.
`NUCLEUS_SESSION_RUNTIME_DIR` mirrors the canonical Nucleus runtime directory
after validation. Launched app commands may not override either value.

`XDG_RUNTIME_DIR` must be an absolute, non-root, existing, non-symlink parent
runtime directory. The Nucleus runtime directory must live directly under that
parent, must use a basename beginning with `nucleus-` and a non-empty id
suffix, must not be a symlink, and must not be an existing non-directory path.
`NUCLEUS_SESSION_ID` must be non-empty and must not contain `/`.

Explicitly set session-control paths are validated as supplied. An empty
`NUCLEUS_SESSION_ID`, `NUCLEUS_SESSION_RUNTIME_DIR`, or
`NUCLEUS_SESSION_STATE_ROOT` is invalid rather than being treated as unset.

When `NUCLEUS_SESSION_RUNTIME_DIR` is set, `nucomp session` treats that
directory as externally owned. It must already exist, and the session leaves
it in place. If `NUCLEUS_SESSION_ID` is also
set, it must match the runtime basename after the `nucleus-` prefix. If only
`NUCLEUS_SESSION_RUNTIME_DIR` is set, the session derives `NUCLEUS_SESSION_ID`
from that basename. When it is not set, the session
owns the default `$XDG_RUNTIME_DIR/nucleus-$NUCLEUS_SESSION_ID` path, removes
any stale directory there before startup, and removes the recreated directory on
exit.

`HOME` must be an absolute non-root path. Nucleus intentionally shares user
home files rather than substituting a synthetic home directory.

`NUCLEUS_SESSION_STATE_ROOT`, when set, must be absolute, must not be `$HOME`
or `/`, must not be a symlink, and must not be an existing non-directory path.
The selected XDG root, including the default `$HOME/.config-nucleus`, must not
be a symlink or an existing non-directory path. The child XDG roots below it
must be real directories, not symlinks.

## Ownership Boundary

`nucomp session` runs in a cgroup the user's systemd manager delegates to
it. Run where its process is not in a delegated unit, as from a greeter or a
VT login, it starts itself as the delegated service
`nucleus-session-<id>.service` in `session.slice`, waits for it, and exits
with its status; the session's compositor reaches the login's logind session
through the `XDG_SESSION_ID` the service inherits. In a delegated unit it
creates `nucleus-session-<id>` under its own cgroup, with the leaves
`supervisor` and `bus` and a directory each for the compositor and the shell,
records that cgroup's path in its status file, and owns:

- starting every child in its role's cgroup, each start of the compositor or
  the shell in a fresh leaf, `compositor/1`, `compositor/2`, and so on, and
  ending a role by killing its cgroup, which ends whatever any start of the
  role started, then removing its leaves
- creating the private runtime directory
- starting the private session bus, a `dbus-daemon` it supervises at
  `$NUCLEUS_SESSION_RUNTIME_DIR/bus`; the bus exiting ends the session
- creating persistent or ephemeral XDG roots
- passing parent audio service coordinates through explicit service env vars
- passing live parent git configuration through `GIT_CONFIG_GLOBAL`
- clearing inherited parent display and bus starter variables
- clearing stale inherited PipeWire/Pulse coordinates when the matching parent
  socket is absent
- stripping launched app command wrappers, such as `/usr/bin/env -i`,
  `/usr/bin/env -S`, or inline assignments, that would clear or override
  session coordinates
- protecting Nucleus session control variables such as `NUCLEUS_SESSION_ID`
  and `NUCLEUS_SESSION_RUNTIME_DIR` from launched app command overrides

The compositor owns:

- binding its Wayland socket inside `XDG_RUNTIME_DIR`
- setting `WAYLAND_DISPLAY` after the socket name is known
- setting `DISPLAY` through the XWayland manager
- running compositor-owned protocol infrastructure such as XWayland
- validating that a session-provided `XDG_RUNTIME_DIR` is an existing
  `nucleus-<id>` directory and matches `NUCLEUS_SESSION_RUNTIME_DIR` /
  `NUCLEUS_SESSION_ID` when those variables are present

The compositor does not own session-manager policy. `nucomp session` is the
production session entrypoint.

Runtime policy is a fixed same-build `SessionConfiguration` created by
`collider run`, parsed by `nucomp session`, and inherited by both
native children from a supervisor-owned descriptor. Scale, present policy, the
display device, the render device, the seat, Vulkan validation, diagnostics,
and wallpaper selection are members of that one record. A session on a seat
other than `seat0` opens its devices through libseat's `noop` backend, which
the session environment selects. The environment remains responsible only for standard
process/session coordinates such as XDG paths, D-Bus, Wayland, PipeWire, and
sanitizer runtime variables.

The descriptor is private, authenticated by process inheritance, and framed by
the transport. Producer and consumers always ship from the same monorepo build.
The wire representation therefore has one exact shape and size contract; it
does not need a protocol version, format magic, or compatibility decoder. A
shape change updates every caller in the same change. The current encoder still
carries legacy magic and version fields; removing those fields and updating its
behavioral tests is required cleanup, not a supported compatibility decision.

## Shell selection and recovery

The supervisor waits for the compositor's first KMS presentation before
starting a shell. `nucomp session --shell PATH` selects one executable.
The supervisor gives that generation its configuration subscription,
private Wayland connection, policy endpoint, control capability and
one-shot readiness descriptor. An ordinary application receives none of
those grants. The receiving service checks the capability and role on
each request. Importing a message type grants no authority.

The supervisor sends the compositor its ends of the policy and Wayland
connections as one private attachment. The compositor consumes it once,
taking a policy channel and ownership of the Wayland descriptor. Dropping
an unused attachment closes both endpoints. A replacement shell receives
its own endpoints directly and needs no access to the attachment channel
or the IPC transport.

The selected executable reports `shellReady` for its own role. The native
shell waits for a GPU-resident wallpaper and accepted wallpaper and bar
presentation on every live output. The supervisor has no dependency on
those surfaces. A replacement can satisfy the same readiness contract
without starting the native UI.

The compositor's `ready` publication carries `sessionLocked`. A shell that
starts into a locked session requests the lock at once and is ready when
its lock screen is accepted on every live output, since no other surface
presents until the unlock. It is ready immediately when another client
holds the lock or it cannot authenticate. A selected replacement that
ignores the value leaves the session blank and locked.

With no selection, the supervisor starts `NucleusShell` beside `nucomp`.
If spawning the selection returns `ENOENT`, no child received its
descriptors. The supervisor retries with that installed native executable
once, using the same descriptors. A missing executable interpreter can
also produce this error. Permission failures, invalid readiness and
startup timeouts remain failures. Once a child starts, only a fresh
generation can replace it. A shell exit leaves applications and the
compositor alive. A compositor exit replaces both children, unless the user
quit, which ends the session. The existing
[relaunch limit](../../architecture/bitmeadow-runtime-architecture.md#session-processes)
applies to either role.

`NucleusSessionMessages` owns the values and codecs. The supported
`NucleusSessionProtocol` facade re-exports those values and provides
the inherited channels. The supervisor owns persistence through the
configuration service. Clients receive validated projections and track
their epoch and generation.

## Modes

The default production mode is isolated:

- private runtime directory
- private session bus
- Nucleus XDG roots
- shared parent PipeWire/Pulse services through explicit env vars
- shared `$HOME`

An integration mode may intentionally share the parent session bus for
debugging parent desktop services, but it is not the default Nucleus app-launch
model and must be opt-in.

## Verification

A valid session proves these checks inside a Nucleus-launched terminal:

```sh
nucomp session --validate
```

End-to-end verification requires a parent-session singleton app to already be
running, then launching the same app from Nucleus and confirming that the new
window appears in Nucleus instead of being forwarded to the parent session.
