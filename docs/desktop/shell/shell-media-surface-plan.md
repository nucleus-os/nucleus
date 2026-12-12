# Shell media surface

Status: deferred until [CEF qualification](../../engine/cef-qualification-plan.md) and
[native shell completion](native-shell-completion-plan.md) pass.

## Invariant

The Apple Music surface runs in a separate service. Its absence, failure
or restart cannot delay desktop input, unlock or shutdown. The shell keeps
its native UI and never executes web content.

## Phase 1 — Establish playback feasibility

Verify the service's actual sign-in, playback, codec and content-protection
requirements with the qualified CEF distribution. Use a test account with
explicit authorization and keep credentials out of traces. Record supported
media paths and failures. Preserve the distribution's codec policy.

**Gate.** Demonstrate authenticated playback, audio ownership and correct
sign-out on the supported configuration before implementing shell controls.
If a required capability is unavailable, record it and keep this plan
deferred.

## Phase 2 — Isolate presentation and input

Exchange typed commands, focused input, lifecycle and GPU-buffer metadata
through a bounded channel. Keep platform handles opaque, use explicit
synchronization and release each frame after its final consumer. Revoke
input and capture when locked. Invalidate outstanding work on service loss.

**Gate.** Exercise crash, restart, blocked delivery, focus transfer,
lock, audio interruption and shutdown during GPU use. Confirm unrelated
shell workflows stay responsive, stale frames cannot reappear and all
resources retire. Record results in [shell architecture](shell-architecture.md).
