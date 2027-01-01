# Shell lock, idle and session plan

Status: active. Start after notifications Phase 3, wallpaper Phase 4 and
theming Phase 4. Complete the inhibitor policy before
the caffeine OSD, bar widget and control center toggle in the
[shell order](../../README.md#desktop-shell-parity).

## Invariant

The compositor enforces the lock. The shell requests it and draws the
trusted UI. Secure coverage survives loss of that UI, sleep and output
replacement. Lock acquisition, secure input, authentication and recovery
run in trusted native Swift. Keep credentials in the secure field only
until transfer to the helper, scrub them on every exit and run PAM modules
only in the helper. Nothing on the lock screen reveals desktop content.

Idle policy belongs to the shell: it decides what happens after how long,
and every inhibitor reaches that one decision. Power actions go through
logind and the session supervisor, never a subprocess.

## Current state

The shell locks when `ext-idle-notify` reports `shell.idle_timeout_seconds`
of inactivity, and at no other time. There is no lock command, no reaction
to logind, and nothing after the lock: the displays stay on. The lock view
is a password field and a status line with hardcoded colors.
`BitmeadowShellPamHelper` answers echo-on prompts with an empty string and
drops informational messages. Correct the stale descriptions of automatic
locking in `ShellHost` and `ShellLockController` in Phase 1.

The lock survives the loss of the shell or the compositor, and a
replacement shell [takes it over](../../architecture/bitmeadow-runtime-architecture.md#rendering-and-presentation).
When another locker dies while the shell runs, the session stays locked and
blank until the shell's idle timeout locks it again. Phase 1 has the shell
take over that lock too.

## Phase 1 — Lock on demand and on system signals

Add the `lock` command for the view, default bind and same-user control
client. Refuse a voluntary lock without an authenticator and explain why.
Accept logind's `Lock` and `Unlock` only from its current bus owner for
this session. Report confirmed transitions through `SetLockedHint` and a
watch event. Keep unlock outside the public command table.

The session supervisor holds the [sleep delay inhibitor](https://systemd.io/INHIBITOR_LOCKS/)
and observes `PrepareForSleep` independently of the UI. On preparation,
arm the compositor's lock gate over the supervised channel immediately,
even without an authenticator. Revoke desktop input and captures, retire
pending unlocked flips and replace or disable every plane. The compositor
acknowledges the lock generation only when every active output is blank,
disabled or showing trusted lock content. Release the inhibitor on that
acknowledgement. The shell can attach its lock surfaces afterward.

Logind can proceed at its delay limit. On timeout, loss of the locker or
missing authentication, keep the gate armed and start trusted native
recovery. Never infer coverage from elapsed time. If coverage cannot be
confirmed, report failure and keep outputs disabled or blank. On resume,
hotplug or restart, establish protection before admitting the first frame
or input. Reacquire the inhibitor for the next sleep cycle. Only the
authorized replacement may take over an abandoned lock. Reject stale
acknowledgements and unlock results.

Exercise command and signal locks, a spoofed signal, a stalled shell, shell
exit, a missing authenticator and expiry before a pending flip completes.
Repeat with no connected outputs, a returning display and two sleep cycles.
Check every plane, capture and input through resume, then authenticate with
the replacement. Repeat the [physical session and capture cases](../compositor/compositor-hardware-qualification.md#procedure).

## Phase 2 — Lock screen content

Draw the lock screen from the palette and tokens of
[theming](shell-theming-plan.md) Phase 1. Show the time and date, the
user's name and avatar, a Caps Lock warning, the keyboard layout with a
switch, battery state, a count of waiting notifications without their
content, and media transport for the active player. The background is the
wallpaper, blurred and tinted from its own file, or the configured fill
color. Add suspend, restart and shut down with the confirmation in Phase 5.

Surface PAM's informational and error messages, and present echo-on
prompts as visible fields.

Gate: the lock view passes its accessibility and keyboard traversal with
the secure field redacted; a screenshot and a capture of the locked session
contain no desktop pixel; reduced motion presents the lock without a
transition; media transport works while locked and no panel, launcher or
clipboard command does.

## Phase 3 — Additional authentication

Use a separate helper process and PAM transaction for each concurrent
method, as [pam_fprintd](https://manpages.debian.org/unstable/libpam-fprintd/pam_fprintd.8.en.html)
requires. Keep the dedicated `bitmeadow` password service. Enable fingerprint
only with a dedicated fingerprint PAM stack using `pam_fprintd` and the
same account policy. Ship and qualify its service template with the
distribution adapters. Both methods must pass authentication and the
helper's `pam_acct_mgmt` policy. A sensor match alone cannot unlock.
Observe PAM retry limits, delays and lockouts.

One native owner arbitrates results for each lock generation. Accept one
success, cancel and reap competing helpers, scrub their state and ignore
late replies. Invalidate all attempts on teardown or a new lock generation.
Allow an opt-in grace period for local input after an idle lock only.
Cancel it on manual lock, system lock or sleep, even if already locked.

Exercise password and fingerprint success in either order, simultaneous
completion, account denial after a match, lockout, device loss and a stale
success after relock. Require one unlock at most, live password entry
after fingerprint loss and no surviving helper. Check the idle grace
period and every transition that cancels it.

## Phase 4 — Idle stages and inhibitors

Replace the single timeout with ordered behaviors under `shell.idle`. Each
has a timeout, a separate timeout while locked, and an action: fade the
displays as a warning, lock, turn the displays off, suspend, lock and
suspend, or run a command. Activity during the fade cancels it.

Turning displays off needs the compositor. Register
`zwlr_output_power_manager_v1` for the supervised shell connection, with
its wire tests; input turns the displays on.

The compositor's idle clock already counts
[idle-inhibit surfaces and `org.freedesktop.ScreenSaver` requests](../compositor/shell-agnostic-compositor-architecture.md).
Count two more kinds there: the Inhibit portal backend and logind idle
blocks. Add a `caffeine` command that holds a manual inhibitor, optionally for a stated time.
Publish its accepted state and expiry for the OSD, bar and control center.
An idle inhibitor cannot suppress an explicit lock or sleep protection.

Gate: virtual-time fixtures run each behavior in order, awake and locked;
an inhibitor of each kind holds every behavior and its removal resumes the
count; a display turned off wakes on input with the lock still covering it.

## Phase 5 — Session menu and privileged actions

Present the session menu as a modal panel: lock, log out, suspend,
hibernate where logind allows it, restart, restart to firmware setup, shut
down, and configured commands. An action starts a countdown that a second
activation skips and Escape cancels. Log out ends the Bitmeadow session
through the session's control request. When an inhibitor blocks an action,
name the application holding it. Reuse the confirmation on the trusted lock
surface for suspend, restart and shut down. Keep the ordinary menu and
custom commands inaccessible while locked.

Register a polkit authentication agent for the session. The prompt is a
trusted modal panel naming the action and its requester. The conversation
runs in polkit's own helper, so the shell process never holds the
credential beyond the secure field's lifetime.

Verify that each confirmed action reaches its owner once, including the
three permitted lock-screen actions. A blocked shutdown names its inhibitor.
Exercise authentication, failure and cancellation for polkit, including
a request waiting for unlock. Run the lock and recovery workflow defined
in native shell completion Phase 6 with the installed surfaces. Record the
rules in [shell architecture](shell-architecture.md).
