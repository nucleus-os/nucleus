# Shell system services plan

Status: active. Phase 1 precedes Phase 4 of
[screen capture](../screen-recording-plan.md), whose portal backend exports
its objects through it.

## Invariant

Each system integration is a service projection. One adapter owns the
protocol objects: D-Bus proxies and exported objects, PipeWire proxies,
kernel files. It publishes an immutable typed snapshot and accepts typed
commands. Views and the [NitroUI evaluation](nitroui-shell-plan.md) see
snapshots and commands only.

- **Loss.** A service that disappears publishes `unavailable`. Replies
  carry the generation they answer and a stale one is dropped. A returning
  service restores exactly one subscription.
- **Idle.** A projection is driven by events. A sampled projection runs its
  timer only while a consumer is visible. An unchanged desktop makes no
  wakeups.
- **Hostile peers.** Every name, string, array and image from a peer is
  bounded and validated before it becomes a snapshot.
- **Off the main actor.** No blocking call, file read or decode runs on the
  shell's main actor.
- **Fixtures.** Each adapter is tested against a private fixture service on
  a private bus or socket, with no live desktop.

Phase 1 is the foundation. Phases 2 through 8 are independent of each other
and ordered by which consumer needs them first.

## Current state

`LinuxDBus` calls methods, reads an interface's properties and subscribes
to signals. Services in the shell's loop queue their requests and take
replies as they arrive, so a bus or service that does not answer leaves the
shell running. The session's `AccessibilityBus` already requests `org.a11y.Bus`
and registers an object handler through `SDBusConnection`. The shell lacks
a reusable API for managing name ownership and exporting services.
`UPowerService` reads the display device. No adapter exists for PipeWire,
NetworkManager, BlueZ, MPRIS, the tray, logind or the Secret Service.

## Phase 1 — D-Bus service foundation

Extend `LinuxDBus` with name ownership (request, queue, loss and
release), typed object export with properties, signals and introspection,
`ObjectManager` and `Properties` caches, name-owner tracking, variants,
dictionaries and arrays, and file descriptor passing. Move the accessibility
bus onto the shared ownership API while preserving its refusal to queue for
an occupied name. Add a fixture harness that starts a private `dbus-daemon`
and scripted peers.

Add the Secret Service client: find, create and delete items by schema,
observe collection lock state, and request an unlock prompt. The NetworkManager
agent, calendar accounts and the sealed state records store their secrets
through it.

Gate: fixtures own a name, lose it to a replacement and reacquire it; a
malformed variant, an oversized array and a method call on a vanished peer
are rejected without affecting other calls; a cancelled call never
delivers; teardown releases every match rule and name.

## Phase 2 — Power, session and account state

- **UPower.** Every device with kind, model, percentage, state, rate, time
  and health; line power; charge thresholds read and toggled; the keyboard
  backlight.
- **Power profiles.** The profile list, the active profile, holds and the
  degraded reason from power-profiles-daemon.
- **logind.** Give the supervisor the session's `Lock` and `Unlock` signals,
  `PrepareForSleep`, the sleep delay inhibitor and its deadline, and
  `SetLockedHint` for [lock recovery](shell-lock-idle-and-session-plan.md).
  Project block inhibitors, `SetBrightness`, and the
  `Can…` queries and calls for suspend, hibernate, reboot, firmware reboot
  and power off. No subprocess runs a power command.
- **Accounts.** The user's real name and avatar from AccountsService, and
  setting the avatar.

Gate: a fixture replays battery discharge to the warning thresholds, a
profile hold, a sleep cycle and a refused power action; each produces one
snapshot change and the documented command result.

## Phase 3 — Audio

Add a PipeWire adapter in `platforms/linux`.

- **Devices.** Sinks and sources with description, port availability,
  volume and mute; the default sink and source, read and set through the
  session manager's default-node metadata so the choice persists.
- **Volume.** Set on the device's active route where it has one, else on
  the node, so the session manager persists it and other mixers agree. The
  ceiling is 100%, or 150% with the overdrive preference.
- **Streams.** Each application stream with its icon, volume, mute and
  target device, and moving a stream to a device.
- **Capture.** A monitor stream producing spectrum bands for visualizers,
  running only while one is visible.
- **Playback.** A sound-theme player for shell and notification sounds.

Gate: a fixture graph adds and removes devices, changes the default from
another client, restarts the daemon mid-drag and delivers a reordered
volume reply; the snapshot converges and an older reply never rewinds a
newer value.

## Phase 4 — Network

- **NetworkManager.** Connectivity, the primary connection, wired and
  wireless devices, access points with strength, band and security, saved
  connections, VPN and hotspot state. Commands: radio on and off, scan,
  connect to open, personal and enterprise (PEAP and TTLS) networks,
  connect to a hidden network, disconnect, forget, set autoconnect, and
  activate or deactivate a VPN, wired or cellular connection.
- **Secret agent.** Register as NetworkManager's agent, answer secret
  requests from a prompt the shell presents, and keep agent-owned secrets in
  the Secret Service.
- **Cellular.** Modem state and access technology from ModemManager.
- **Radios.** rfkill state for Wi-Fi and Bluetooth.

Gate: fixtures cover a scan, a wrong password, a cancelled prompt, an
enterprise connect, a VPN that needs a secret, a NetworkManager restart
during activation and malformed access-point data.

## Phase 5 — Bluetooth

BlueZ adapters with power, discoverable and discovering state; devices with
kind, paired, trusted, connected, signal and battery; and connect,
disconnect, pair, trust and forget. Register a pairing agent for
confirmation, PIN, passkey and service authorization, presented by the
shell.

Gate: fixtures pair with each agent method, cancel mid-pairing, lose the
adapter while connecting and restart `bluetoothd`.

## Phase 6 — Media and tray

- **MPRIS.** Players discovered by name, the active player, metadata and
  art decoded off the main actor, position, and play, pause, stop, next,
  previous, seek, volume, shuffle and repeat. Apply
  [offline mode](shell-configuration-and-control-plan.md#phase-4--shell-schema-and-offline-mode)
  to remote artwork while retaining local and cached art.
- **StatusNotifierItem.** Own `org.kde.StatusNotifierWatcher` when no
  watcher exists, register as a host, and track each item's identity,
  status, icon name or pixmap, attention and overlay icons and tooltip.
  Commands: activate, secondary activate, context menu and scroll.
- **dbusmenu.** Layout with nested submenus, separators, checkboxes,
  radios, icons, enabled and visible state, `AboutToShow`, and event
  delivery.

Gate: fixtures cover a player that vanishes mid-seek, an item that changes
icon while its menu is open, an item with no menu, a menu layout that
changes under the pointer and oversized pixmaps.

## Phase 7 — Display and input state

- **Brightness.** Internal panels through logind's `SetBrightness`, with
  external changes observed from the kernel. External displays through
  DDC/CI on the connector's I2C device, in a worker with bounded retries;
  a display without access reports unsupported.
- **Keyboard.** The compositor publishes layout names, the active layout
  and lock-key state as a control watch event, and accepts next, previous
  and set requests.
- **Workspaces.** Bind `ext-workspace-v1` in the shell's client stack and
  project groups, workspaces, state and activation.

Gate: a brightness drag on two displays coalesces writes and ends at the
requested value; a layout switch from a bind and from the shell agree; a
workspace added, removed and activated during an output change leaves one
entry each.

## Phase 8 — System statistics and privacy

- **Statistics.** CPU total and per core, frequency and temperature, load,
  memory and swap, disk usage by path, network rates by interface, and GPU
  usage, memory and temperature from kernel interfaces. Sampling runs only
  while a consumer is visible.
- **Privacy.** Microphone and camera use from the PipeWire graph, with the
  using application. Screen capture comes from the compositor's capture
  session event of [screen capture](../screen-recording-plan.md) Phase 5.
- **Screen time.** Foreground time per application from the activated
  toplevel, kept in the state store.

Gate: with no consumer visible the statistics sampler makes no wakeups; a
fixture graph starts and stops a microphone and a camera stream and the
indicator names the application; screen time survives a shell restart.
Record the adapter rules in [shell architecture](shell-architecture.md).
