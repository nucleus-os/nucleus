# Shell lock, idle and session plan

Status: active. Start after Phase 2 of
[system services](shell-system-services-plan.md) and Phase 3 of
[surface hosting](shell-surface-hosting-plan.md).

## Invariant

The compositor enforces the lock; the shell asks for it and draws it. Once
a lock is requested the desktop is covered on every output before anything
else happens, including sleep. Lock acquisition, secure input,
authentication and recovery run in trusted native Swift, whatever authors
the rest of the shell. Credentials and PAM modules stay in the helper
process. Nothing on the lock screen reveals desktop content.

Idle policy belongs to the shell: it decides what happens after how long,
and every inhibitor reaches that one decision. Power actions go through
logind and the session supervisor, never a subprocess.

## Current state

The shell locks when `ext-idle-notify` reports `shell.idle_timeout_seconds`
of inactivity, and at no other time. There is no lock command, no reaction
to logind, and nothing after the lock: the displays stay on. The lock view
is a password field and a status line with hardcoded colors.
`PamAuthenticator` answers echo-on prompts with an empty string and drops
informational messages. Comments in `ShellHost` and `ShellLockController`
still say nothing locks on its own; correct them in Phase 1.

## Phase 1 — Lock on demand and on system signals

Add the `lock` shell command, bound by default. Lock on logind's `Lock`
signal and unlock on `Unlock`. Hold a logind delay inhibitor and, on
`PrepareForSleep`, release it only after a lock surface has presented on
every output. Report the state with `SetLockedHint` and a watch event.

Gate: fixtures lock by command, by signal and before a sleep cycle; the
inhibitor is released only after every output presents; a display returning
during sleep is covered before it shows a frame; a lock requested with no
authenticator is refused with a stated reason.

## Phase 2 — Lock screen content

Draw the lock screen from the palette and tokens of
[theming](shell-theming-plan.md) Phase 1. Show the time and date, the
user's name and avatar, a Caps Lock warning, the keyboard layout with a
switch, battery state, a count of waiting notifications without their
content, and media transport for the active player. The background is the
wallpaper, blurred and tinted from its own file. Offer suspend, restart and
shut down, each behind the session menu's confirmation.

Surface PAM's informational and error messages, and present echo-on
prompts as visible fields.

Gate: the lock view passes its accessibility and keyboard traversal with
the secure field redacted; a screenshot and a capture of the locked session
contain no desktop pixel; reduced motion presents the lock without a
transition; media transport works while locked and no panel, launcher or
clipboard command does.

## Phase 3 — Additional authentication

Verify a fingerprint through fprintd while the password field waits, and
restart the scan after a failed match. Report PAM lockouts and delays as
PAM states them. Allow a grace period after an idle lock during which any
input unlocks without a credential; it never applies to a lock by command,
by signal or before sleep.

Gate: fixtures unlock by fingerprint, by password while a scan is pending,
and within the grace period; fprintd vanishing mid-scan leaves the password
path working; a manual lock ignores the grace period.

## Phase 4 — Idle stages and inhibitors

Replace the single timeout with ordered behaviors under `shell.idle`. Each
has a timeout, a separate timeout while locked, and an action: fade the
displays as a warning, lock, turn the displays off, suspend, lock and
suspend, or run a command. Activity during the fade cancels it.

Turning displays off needs the compositor. Register
`zwlr_output_power_management_v1` for the supervised shell connection, with
its wire tests; input turns the displays on.

Count four kinds of inhibitor in one place: the compositor's idle-inhibit
surfaces, `org.freedesktop.ScreenSaver` inhibits on a name the shell owns,
the Inhibit portal backend, and logind idle blocks. Add a `caffeine`
command that holds a manual inhibitor, optionally for a stated time.

Gate: virtual-time fixtures run each behavior in order, awake and locked;
an inhibitor of each kind holds every behavior and its removal resumes the
count; a display turned off wakes on input with the lock still covering it.

## Phase 5 — Session menu and privileged actions

Present the session menu as a modal panel: lock, log out, suspend,
hibernate where logind allows it, restart, restart to firmware setup, shut
down, and configured commands. An action starts a countdown that a second
activation skips and Escape cancels. Log out ends the Nucleus session
through the session's control request. When an inhibitor blocks an action,
name the application holding it.

Register a polkit authentication agent for the session. The prompt is a
trusted modal panel naming the action and its requester. The conversation
runs in polkit's own helper, so the shell process never holds the
credential beyond the secure field's lifetime.

Gate: each action reaches logind once; a blocked shutdown names its
inhibitor; a polkit request authenticates, fails and cancels correctly, and
a request arriving while locked waits for unlock. Repeat the lock and
recovery workflow of native shell completion Phase 6. Record the rules in
[shell architecture](shell-architecture.md).
