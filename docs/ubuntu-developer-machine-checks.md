# Ubuntu developer machine checks

Status: open. Each check below needs an Ubuntu x86_64 developer machine,
26.04 or newer; hosted CI cannot run it, or cannot run it with the access it
needs. A finished check records its result in the plan or document it serves,
and leaves this list.

Set the machine up once with `tools/collider setup --install`, with the
declared Swift release first on PATH. A machine whose packages differ from
`collider/roles.json` builds what it cannot fetch under its own keys; its
results stand, and a measurement records the machine's Ubuntu release beside
it.

## 1. Development session from a seat

The frameworks plan's Phase 2 gate: the development runtime starts a session
from installed frameworks. From a free virtual terminal on a machine with a
GPU, run `collider run`, which installs the runtime and starts the
development session; then `collider run --profile`, which records a Tracy
capture and summarizes it.

The same session closes the hardware half of Phases 3 and 4 of the
[GPU driver capability adoption plan](gpu-driver-capability-adoption-plan.md):

- The compositor log's attach line for each output names its scanout format
  and each slot's modifier, chosen from the primary plane and the renderer's
  render-target table.
- A fullscreen client that allocates from its surface feedback's scanout
  tranche scans out directly: the log reports `direct-scanout eligible` for
  its output. A fullscreen Nucleus application is such a client: its log
  reports `allocates … from a scanout tranche`, which closes the scanout
  half of Phase 3 of the [color management plan](color-management-plan.md);
  the lanes' virtual outputs have no planes to offer one.

It also covers the shell's frame pacing under the presentation clocks of the
[runtime architecture](nucleus-runtime-architecture.md#presentation-clocks), which no lane can drive:

- The bar, wallpaper, and notification surfaces animate at the display's
  rate, and stay idle, using no CPU, once their animations settle.
- On two outputs, switching one output's workspace leaves the other output's
  bar responsive.

And it closes the seat half of the session's process topology in the
[runtime architecture](nucleus-runtime-architecture.md#session-processes):

- `ps --forest` under the session shows `nucleus session` with
  `dbus-daemon`, `NucleusCompositor`, and `NucleusShell` as its children,
  and no other Nucleus process until the lock screen authenticates.
- `nucleus session --validate`, run in a terminal the session launched,
  reports that the environment matches the
  [session contract](nucleus-session-contract.md), and a singleton app
  already running in the parent desktop opens its window in Nucleus.
