# Shell notifications and OSD plan

Status: active. Start after bar and widgets Phase 2. Complete Phases 1
through 3 before [lock, idle and session](shell-lock-idle-and-session-plan.md).
Resume at Phase 4 once that plan supplies the caffeine command.

## Invariant

The shell owns `org.freedesktop.Notifications` on the session bus. Every
notification, whatever its path, enters `NotificationService`, the one
store; toasts, history and the lock screen are views of it. A sender is an
untrusted peer: its text is plain text, its images are bounded and decoded
off the main actor, and a flood from one sender cannot starve another or
the shell.

An OSD reports a change of state the user caused elsewhere. It is driven by
the projection that changed and never by the key that asked.

## Current state

`NotificationService` models sources, replacement, actions, activation
tokens, urgency, progress and icons. No source is attached and no name is
owned, so nothing is ever shown. The list surface is on the first output,
is rebuilt on every change, and has no timeout.

## Phase 1 — Own the notification service

Export `org.freedesktop.Notifications`: `Notify`, `CloseNotification`,
`GetCapabilities`, `GetServerInformation`, and the `NotificationClosed`,
`ActionInvoked` and `ActivationToken` signals. Advertise and implement
`actions`, `body`, `icon-static`, `persistence` and `inline-reply`. Read the
hints: urgency, category, desktop entry, image data and path, transient,
resident, progress value and sound. Attach it to `NotificationService` as a
source.

Serve `org.freedesktop.impl.portal.Notification` beside the capture
backends, so sandboxed applications reach the same store.

A notification holds its image: the sender's bytes with their layout, and
the registration made from them. Image registration never shares by content
([image file loading](../../frameworks/ui/image-file-loading.md)), so the
notification decides when an image is unchanged. A replacement whose image
equals the one held, compared byte for byte, keeps the registration; any
other image is registered anew. The model carries the image itself in place
of `iconDigest`: a digest is not an identity a sender can be trusted with.

Bound each sender's live notifications, text length and image size.
Activation hands the sender an `xdg-activation` token. The compositor's own
action notices arrive through this name like any sender's.

Gate: fixture senders exercise replacement, close by sender and by user,
actions, reply, activation tokens, every hint and expiry; a hostile sender
floods, sends oversized images and markup, and vanishes with notifications
live. Other senders and the shell stay responsive and every notification
closes exactly once.

## Phase 2 — Toasts

Present toasts on the stack role.

- **Content.** Application icon and name, summary, body, image, progress,
  action buttons, and a reply field that takes keyboard focus only when
  activated.
- **Time.** The sender's timeout or a default by urgency. The countdown
  pauses under the pointer and while a reply is being typed. Critical
  notifications stay until dismissed.
- **Stack.** A position, an output or the focused output, a maximum number
  visible with the rest queued, and displacement when one leaves.
- **Privacy.** While locked, the lock screen shows a count and no content.
  A notification may be excluded from captures.

Gate: fixtures stack past the maximum, dismiss from the middle, reply,
invoke an action on a toast whose sender has gone, move the stack between
outputs at different scales, and verify lock-screen redaction.

## Phase 3 — History, do not disturb and rules

- **History.** A sealed record in the state store with a retention period,
  grouping by application and an unread count.
- **Do not disturb.** Toggled by command; optionally on while locked and
  while the screen is shared. Critical notifications pass.
- **Rules.** Per application or category: show a toast, keep in history,
  play a sound, pass do not disturb, and override the timeout.
- **Sounds.** A sound-theme event on arrival through the audio adapter's
  player, honoring the sender's suppression hint.

Gate: history survives a shell restart and a keyring lock; a rule applies
to a matching sender and no other; do not disturb holds toasts and still
records history.

## Phase 4 — OSD

Present one OSD on the stack role for: output and input volume, brightness
per display, keyboard backlight, media track change, lock keys, keyboard
layout, power profile, night light, caffeine, do not disturb, Wi-Fi and
Bluetooth radios, and a custom value sent by command. Consecutive changes
update the visible OSD and restart its timeout. `shell.osd` states the
position, orientation, timeout, outputs and which kinds appear.

Add shell commands for volume, microphone, brightness, keyboard backlight
and media transport, and bind the media and brightness keys to them by
default.

Hold a volume key and verify one OSD follows the accepted value. Change
the volume from another client and observe the same OSD. Check manual
inhibition and expiry against the accepted caffeine state. Disabled kinds
stay hidden and no OSD takes focus or input. Record the notification rules in
[shell architecture](shell-architecture.md).
