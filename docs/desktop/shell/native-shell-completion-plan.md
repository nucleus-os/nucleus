# Native shell completion plan

Status: active. Phase 1 follows the [Linux application host plan](../../platforms/linux/linux-app-host-plan.md). Resume at Phase 2 after [screen capture and recording](../screen-recording-plan.md) and Linux SDK qualification.

## Invariant

Use the shared host assembly and typed service projections established in
[system architecture](../../architecture/nucleus-system-architecture-plan.md) Phase 8. Each
feature must handle service loss without making views own protocol objects.
Exercise permission failures and recovery through the product surface.

`nucleus-shell` is the installed first-party shell. It runs Swift and
NucleusUI out of process and owns shell policy only. The compositor remains shell-agnostic. Typed
service projections own system integration; views never own D-Bus, process, or
privileged clients. There is no Noctalia runtime, fallback, launcher, asset, or
compatibility path.

The native bar framework, per-output surfaces, taskbar, clock, battery widget
and panel, notification surfaces, launcher service, application index, UPower,
lock screen, configuration subscription, accessibility bridge, and
demand-driven rendering are implemented.

Retain the completed Swift workflows, traces and fixture inputs as the
baseline for the later [NitroUI decision](nitroui-shell-plan.md). This
plan requires no JavaScript tooling or second shell implementation.

## Phase 1 — Night light from sunset to sunrise, with shell controls

Night light already renders as Night Shift does, and in some respects
better: each output's final pass, or its display plane where the plane's
color pipeline can, shifts the white point after the display's own color
conversion, captures and screen sharing see unshifted colors, and the fade
is even in mireds. What it lacks is everything a user touches. It runs only
on a fixed `HH:MM` schedule set in the configuration file, and nothing in the
shell turns it on, off, or warmer.

**Schedule.** `NightLightConfig.schedule` becomes a choice of `sunset`
(sunset to sunrise, the default once night light is enabled), `custom` with
the existing `from` and `to`, or `manual`. The compositor computes sunset and
sunrise itself, locally, with NOAA's solar position equations, at the
session's location for each local day; the 30-minute fade starts at sunset
and at sunrise. Where the sun does not set it never comes on, and where it
does not rise it stays on all day. The location is, in order of preference:
a `location` the configuration states; the location the shell reports
(below); or the coordinates `zone1970.tab` gives the session's time zone,
which needs no permission and is accurate to the time zone's breadth. No
location ever leaves the machine, and the compositor never asks a network
service.

**Location.** Precise location is the user's choice, off by default, as on
macOS. When the shell preference allows it, the shell's location service
projection asks GeoClue as the session's agent, rounds the position to about
a kilometre, and hands it to the compositor through a typed control request;
the compositor keeps the last reported position for the session only.
Revoking the preference or losing GeoClue returns the compositor to the
time-zone estimate.

**Overrides.** A user's toggle overrides the schedule until its next
transition, as Night Shift's does: turning night light off at night keeps it
off until the next sunset, and turning it on by day ("on until tomorrow")
keeps it on until the next sunrise, or the next `to` time. In `manual`, the
toggle simply holds. An override fades like a scheduled change, but over
two seconds. It lives in the compositor's runtime state, so it survives the
shell restarting, and a compositor relaunch returns to the schedule.

**Control.** The control protocol gains `night-light` requests (status, on,
off, toggle, preview a temperature, end a preview) and a `night-light`
watch event, so the shell and `nucleus msg night-light` observe one state:
whether it is on, the current and target temperatures, why (schedule,
override, or manual), the next transition and its time, and the location's
source. A preview holds a temperature for as long as a slider is being
dragged, even by day, and ends when the drag does; the committed warmth is
written to the configuration through the configuration owner, as any
setting is.

**Shell.** A night light control joins the bar's panels, built on the
battery panel's surface lifecycle until Phase 3 unifies panel hosting: the
toggle with its state ("On until sunrise", "Off until 21:14"), a warmth slider
that previews live, and the schedule choice (sunset to sunrise, custom times,
manual) with the precise-location preference. Every control is reachable by
keyboard and carries accessibility semantics.

Gate: sunset and sunrise match NOAA's reference values within a minute at
latitudes from the equator to beyond the polar circles, across daylight
saving changes, with polar day and night handled; the time-zone estimate
resolves every `zone1970.tab` zone; virtual-time tests take overrides and
previews through each schedule transition, including a toggle at night held
until the next sunset and a preview ending back at the scheduled state; a
shell fixture toggles and drags the warmth through the panel and observes
the compositor's watch events and the written configuration; and in the
session lane, `nucleus msg night-light on` and a preview change what the
virtual display is sent while a capture stays unshifted.

## Phase 2 — Complete bar services and widgets

Add volume, network, StatusNotifierItem tray, and workspace projections with
typed snapshots and actions. Add per-output bar configuration before consuming
it. Preserve output-keyed retained widget identity, service-loss state, and idle
operation without per-frame polling.

Gate: behavioral fixtures cover reconnect, output replacement, configuration
replacement, malformed service data, widget actions, and idle wakeups.

## Phase 3 — Unify transient panel hosting

Extract the shared lifecycle already proven by the battery and notification
surfaces into one panel host for placement, constrained geometry, scrolling,
focus dismissal, keyboard navigation, clipping, and teardown. Move battery,
notifications, and night light onto it, then add network, volume, tray-menu, and launcher panels.

Gate: every panel behaves across fractional scale, multiple outputs, focus loss,
output removal, service restart, and constrained geometry without duplicate
surface ownership.

## Phase 4 — Complete native service ownership

Finish StatusNotifierItem/dbusmenu, NetworkManager, PipeWire audio control,
freedesktop notifications, provider-neutral application search/launch, power
actions, clipboard-mediated actions, and shell preferences. Each adapter
publishes immutable typed state and accepts typed commands.

Gate: private fixture services prove reconnection, malformed peer handling,
cancellation, authorization, and teardown without a live desktop.

## Phase 5 — Complete shell accessibility and security

Finish keyboard navigation and semantic coverage for every shell surface,
reduced-motion/contrast/transparency behavior, secure lock-screen transitions,
and privileged-action mediation. Keep compositor-global authority unavailable
to the shell unless a narrow authenticated capability requires it.

Gate: AT-SPI behavior, hostile service fixtures, PAM isolation, privilege
denial, session failure, and complete teardown pass.

Automate the fixture and session cases. Reserve human assessment for
interactive behavior that those lanes cannot observe. Exercise a real IME in
a native editor and on the shell lock screen. Check key repeat, preedit
replacement, commit, focus transfer, cancellation, failed-authentication
reset, and teardown. The existing editor and wire suites cover UTF conversion,
stale serials, secure-field redaction, and credential zeroization.

## Phase 6 — Qualify the daily-driver shell

Drive the installed shell through its ordinary interfaces. Use private
services for deterministic failures and the shipped session for cross-process
behavior. Repeat the affected [physical scenarios](../compositor/compositor-hardware-qualification.md)
after changes to output handling, capture, lock or session ownership.

| Workflow | Required outcome |
| --- | --- |
| Launch and switch | Search, launch, focus, switch workspaces and return by keyboard. Restore focus after dismissing a panel and after its output disappears. |
| Service loss | Restart audio, network, tray and notification services during pending actions. Show unavailable state, reject stale replies and restore exactly one subscription and view per item. |
| Mixed scales | Move panels and notifications between outputs, resize and remove the active output. Keep text crisp, placement constrained and controls reachable by keyboard and assistive technology. |
| Lock and recovery | Lock during input, sharing and a pending privileged request. Restart the shell while locked, fail authentication, then unlock successfully. Verify no desktop exposure, stale grant, credential residue or input delivered to the inactive surface. |
| Idle and shutdown | After repeated open, dismiss and restart cycles, return to the measured idle wakeup and frame baseline. Close the session with requests in flight and verify resource recovery. |

Record the [application and shell traces](../../graphics/render-benchmarking.md#application-and-shell-traces)
for the Swift baseline. Exercise panel reveal over moving content, launcher
navigation, notification dismissal and a continuous control with a delayed
service response. Use native fixtures for interactions outside the installed
feature set. Keep the input sequences, presentation identities and resource
counts reproducible for the NitroUI comparison.

Run the [foreground delivery probe](../../graphics/render-benchmarking.md#wayland-session-delivery)
during service churn. Repeat the [UI stall and contention cases](../../graphics/render-benchmarking.md#desktop-responsiveness)
with a configured shell animation, a pending panel resize and a lock
transition. Service replies must never enter the display or GPU owner.
Check that revocation takes priority over stale panel and cursor state.
Require no extra missed presentation deadlines against
the matched baseline and no regression beyond measured input latency noise.
Retain failure traces with sensitive fields removed. Qualify the optional
[media surface](shell-media-surface-plan.md) separately after CEF is available.

Gate: the installed runtime contains only the native shell path and every
required shell capability works in the supported environment. A deliberately
missing prerequisite produces the expected actionable startup failure.
Publish the workflow results, move durable rules into [shell architecture](shell-architecture.md)
and remove the completed plan from active execution.
