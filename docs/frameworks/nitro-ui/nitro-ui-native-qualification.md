# Native NitroUI qualification

Compare an ordinary Swift application with the same application written
in React. Both use BitmeadowUI, the same host and the same rendering path.
Keep this comparison reproducible as the renderer, bindings and SDK change.
The [platform plan](nitro-ui-platform-plan.md) owns the implementation.
The [SDK plan](nitro-ui-sdk-plan.md) owns independent consumption.

**Evidence pending.** The [layout measurements](../ui/native-layout-qualification.md)
and [browser experiments](nitro-ui-platform-plan.md#why-use-the-browser-engine)
do not measure an installed React application.

## One application

Use a small editable list with stable row IDs, Unicode labels and a filter.
Fix the data, font, scale, viewport and input sequence. The Swift control
builds without any JavaScript dependencies. The hand-written TypeScript
version uses React, NitroUI, Nitro through JSI and Hermes. Both call the
same asynchronous Swift store. Expose only typed load and save operations
for the fixture's own records. Include the base revision with a save.
Keep record ownership outside the view hierarchy.

1. Open a real window. Type a label through an input method, change the
   selection and commit the edit. Save, close and reopen. Delay a write,
   reject a conflicting edit and fail a save. Check the visible draft and
   last committed value separately. This is the first renderer exercise.
2. Traverse with the keyboard, invoke a command, scroll, filter and reorder
   while editing. Resize, move focus and remove a focused row. Compare
   selection, caret, scrolling, accessibility names, roles, actions and
   notifications through the host. Require one event per action. Repeat
   with the [large collection](nitro-ui-native-integration-plan.md#phase-4--prove-interaction-and-collection-parity).
3. Embed and detach a root during pending work. Remount with a new
   attachment. Deliver the old callback, timer, input and save result.
   Verify the new root receives none of them. A completed write remains
   observable through the store. Reopen against its current revision.

## Independent lifetimes

Exercise each boundary independently. Record the owner that cancels work
and the last event after which its resources can be reclaimed.

| Arrangement | Failure and expected result |
| --- | --- |
| Two roots on one runtime | Close one mid-commit or during a callback. Defer destruction until safe. The other retains its state. A synchronous stall delays both roots. |
| Two runtimes | Omit a class from one registry. Reject its lookup, foreign view handles and callbacks after runtime replacement. Closing one registration cannot retire the other. |
| Two application processes | Block one UI actor, then end that process during a save or outstanding frame. Drive fresh input in the other window throughout. Verify its state, response and continued presentation. Reopen the failed application from its records. |

Bound queued work. Repeat close and restart with pending image loads,
subscriptions and frame leases. Check registrations and native resources
after callbacks drain and the GPU finishes its last use. Keep wrappers
reachable during cleanup, then check heap retention separately. A helper
process measures the effect of failure on its neighbor. Qualifying a
sandbox requires testing the actual OS policies and host services.

## Measurement and acceptance

Run release builds on physical macOS and Linux displays under the
[benchmark rules](../../graphics/render-benchmarking.md). Before comparing,
record the workload revision, run count, warmup, hardware, display mode,
load, toolchain and package pins. Set absolute limits per host and allowed
overhead relative to Swift for the measures below. Keep the existing
[layout budgets](../ui/native-layout-qualification.md#swift-solver-targets).
Alternate matched runs. Keep tracing overhead out of budget runs.

- Measure cold launch and warm reopen to the first useful edit. Record
  when input is accepted and when its result first appears. Report median
  and p99 input latency, frame time, missed refreshes and coverage for
  single-window and concurrent use.
- Follow the edit through dispatch, callback and microtask drain, React
  render and commit, binding calls, layout, publication, submission and
  presentation. Count crossings, string copies and synchronous reads.
  Separate time nested in another interval to avoid counting work twice.
  Use [window frame timing](../../graphics/application-render-qualification.md#window-frame-timing)
  and its per-window report. Record estimates and missing feedback.
  Submission, receipt and ongoing animation cannot prove a new input
  reached the display.
- Record idle CPU and wakeups, collection pauses, peak and retained
  process memory, graphics storage and growth across repeated teardowns.
  Compare the host alone, one application and the incremental cost of a
  second. Report shared allocations once.

Record results here by host, SDK and workload, with sample counts, limits,
misses and reproducible differences. A required check with missing evidence
stays open. Diagnose regressions against the Swift control before changing
the renderer, scheduling or binding strategy. Repeat affected cases on
the staged SDK and confirm the released consumer independently.
