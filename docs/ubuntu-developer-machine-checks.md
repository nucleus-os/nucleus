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
