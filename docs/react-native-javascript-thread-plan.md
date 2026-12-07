# React Native JavaScript Thread Plan

Status: active; Phases 1–3 implemented, awaiting their gates.

## Invariant

Each React Native runtime runs on a JavaScript thread of its own, as React
Native's iOS and Android hosts run it. The main actor never runs JavaScript
and never waits for it.

- **The JavaScript thread** owns the Hermes runtime and everything that
  touches it: bundle evaluation, TurboModules, timers, `requestAnimationFrame`
  callbacks, Fabric's commits and layout, text measurement for layout, and
  the inspector's runtime work. Its queue drains in order, one task per turn,
  with microtasks drained after each task.
- **The main actor** owns what the user sees and touches: mounted views,
  presentation frames, and Reanimated's UI worklet runtime. Fabric's
  transactions are captured on the JavaScript thread as they commit, as
  React Native's Android mounting manager captures them, and handed to the
  thread-safe mount consumer, which applies them on the main actor.
- **Crossing threads.** The main actor reaches JavaScript only by queuing
  work on the JavaScript thread. A call from Swift returns once its work is
  queued, so calls run in the order they were made; a call whose outcome
  Swift needs returns a `RuntimeCall` whose value the caller can await. Input
  is queued on the JavaScript thread and dispatched there through the
  mounted views' event emitters, and the event beat runs on the JavaScript
  thread after the task that requested it. The JavaScript thread reaches the
  main actor through the runtime's main queue, which Swift drains when its
  wake fires.
- **Breakpoints.** A runtime paused in the debugger stops only its JavaScript
  thread. The view keeps drawing, and shows React Native's paused overlay,
  whose Resume button resumes the runtime.

## Established state

The runtime is driven by its owner, the main actor: every facade call runs
within a `JavaScriptExecutionContext` scope on the calling thread, and work
queued from elsewhere waits for the owner to drain it, woken by a wake
handler. Fabric's transactions reach Swift synchronously inside the commit
that produced them. Text is measured with NucleusUI's main-actor
`TextSystem`. Worklets' UI scheduler is the owner too. A breakpoint pause
blocks the main actor, so nothing draws until DevTools resumes.

## Phase 1 — Text measurement off the main actor

- NucleusUI gains a `TextMeasurer`: a `Sendable` value from a text system,
  usable on any thread, that lays out attributed text with the system's
  backend and returns its size and line metrics. Its layouts agree with the
  text system's own, because both run the same backend over the same font
  collection.
- `TextLayoutBackend` provides a measurer. The Skia backend's measurer calls
  the C++ text layout service directly, which is already safe on any thread;
  the run scaling the backend applies before laying out is shared by both
  paths rather than duplicated.
- React Native's text layout manager measures with the runtime's measurer,
  without the main actor.

Gate: NucleusUI tests measure attributed text with several fonts, sizes,
line heights, and container widths through a measurer on a detached task and
through `TextLayout` on the main actor, and observe identical sizes; a test
measures concurrently from several tasks.

## Phase 2 — The JavaScript thread

- **The thread.** The runtime host creates its JavaScript thread, a
  `TaskThread` that runs ready tasks in order and delayed tasks when due, and
  waits while it creates Hermes there. `RuntimeJSCallInvoker` queues onto the
  thread and drains microtasks after each task; its `invokeSync` runs inline
  on the thread and blocks a caller elsewhere until the work runs.
  `JavaScriptExecutionContext`, the owner call, the wake handler, and
  `drainPendingJSCalls` are deleted with every caller.
- **The facade.** Every call queues its work on the JavaScript thread and
  returns. Calls with an outcome (evaluating a bundle or source, installing
  Fabric, running a surface, profiling, attaching the inspector) take a
  completion, called exactly once: with the outcome, or with an error when the
  runtime is destroyed before the call runs. Swift exposes them as a
  `RuntimeCall`; a failure no caller awaited is logged. Thread-safe reads
  (surface and mount counts, the responder state) read atomics and
  mutex-guarded state directly.
- **Mounting.** The mounting observer captures each transaction on the
  JavaScript thread under a lock it shares with Reanimated's synchronous
  updates and view commands, so their mount events never interleave; the
  mount consumer applies them on the main actor in order. The record of
  mounted views and the responders input targets are mutex-guarded.
- **Frames.** A presentation frame runs, on the main actor, Reanimated's and
  the animation backend's frame callbacks, then queues the frame's
  `requestAnimationFrame` callbacks on the JavaScript thread with the same
  timestamp. Frame requests and cancellations always reach the platform on
  the main actor.
- **Reanimated.** Worklets' UI scheduler runs UI jobs on the main actor
  through the main queue, so the UI worklet runtime lives there, and
  `synchronouslyUpdateViewOnUIThread` applies props to the mounted view
  directly.
- **Swift modules.** Development requests, host commands, the image loader,
  and the JavaScript log reach Swift from the JavaScript thread and hop to
  the main actor where they touch it.
- **Teardown.** Destroying a runtime cancels its presentation frame on the
  main actor, shuts the main queue, destroys the runtime on its JavaScript
  thread after the tasks already queued there, and joins the thread. A view
  resumes a runtime paused in the debugger before destroying it.

Gate: every runtime lane passes with JavaScript off the main actor, and a
test observes it there: while a press handler runs for a second, the main
actor keeps turning and laying the view out, with no turn longer than 250
milliseconds, and the press still applies. A ThreadSanitizer run of the
runtime harness, which queues calls from the main actor and device events
from another task while timers fire, reports no race.

## Phase 3 — Debugging without stopping the view

- While DevTools holds the runtime paused, the view shows React Native's
  paused overlay with DevTools' message and a Resume button, and keeps
  presenting frames and handling input.
- Resume, and DevTools clearing its paused message, remove the overlay.

Gate: the DevTools breakpoint test of the
[development mode plan](react-native-development-mode-plan.md) observes the
overlay while paused, presses Resume on it, and observes the press apply.
