# Linux window-client unowned-reference crash

Status: open. Hosted CI's Linux `test.core` and `sanitize.undefined` lanes
fail on it; it is accepted until it is reproduced on an Ubuntu developer
machine.

## Symptom

Two Linux integration test targets trap with
`Fatal error: Attempted to read an unowned reference but object 0x… was
already destroyed`:

- `NucleusWindowClientPasteboardIntegrationTests`, in
  `productionEndpointsRejectOversizedTransferAndRecover()`, in the debug
  `test.core.linux-x86_64` lane;
- `NucleusWindowClientInputIntegrationTests`, in
  `ordinaryWindowAndPopupRolesConfigureThroughPublicClientAPI()`, in the
  `sanitize.undefined.shell-wire-boundaries` lane.

Both run the compositor's Wayland runtime and a window client in one process.
The trap aborts the test process, so every later target in the lane reports
`blocked`. macOS is unaffected: the code is Linux-only.

## Mechanism

When the last reference to a main-actor object drops off the main actor, its
`isolated deinit` does not run in place: it is queued as a job on the main
actor and runs later. Any `unowned` reference that deinit, or a callback that
can run before it, reads may by then name a freed object. A standalone Swift
program reproduces the exact message this way.

## Tried

Each change made the named references `weak` and skips the work once the
owner is gone; none removed the trap, and each remains correct on its own.

- The window client's seat and text-input listeners' owners.
- `WlDataSource.dataExchange`, `ZwlrLayerSurface.shell`, `SeatBinding.seat`,
  `ZxdgExported.foreign`, and `XdgPopup.shell` / `XdgToplevel.shell`
  (`4fc7e936`).
- `WindowList`'s window callbacks, and the virtual keyboard's and pointer's
  `host` (`c8afa045`).

## Missing evidence

No backtrace reaches the log. Linux test lanes set `SWIFT_BACKTRACE` and name
the toolchain's `swift-backtrace-static`, yet the trap prints only the fatal
error. The likely cause is that Ubuntu's Yama `ptrace_scope=1` stops the
backtracer, a child of the crashed process, from reading its parent; this is
unconfirmed.

## Next steps

On an Ubuntu 26.04 developer machine:

1. Run `collider test 'core.linux-*' --filter productionEndpointsRejectOversizedTransferAndRecover`.
2. If no backtrace prints, retry with `sudo sysctl kernel.yama.ptrace_scope=0`;
   if that prints one, make the test lanes' backtraces independent of it.
3. Otherwise run the test runner under `lldb` and break on
   `swift_abortRetainUnowned` to name the reference and its owner.
4. Fix that reference, then search for the same pattern across the
   compositor runtime and window client rather than weakening references
   one at a time.
