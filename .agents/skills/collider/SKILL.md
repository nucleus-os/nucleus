---
name: collider
description: Build, test, inspect, and operate the Bitmeadow repository with its Collider CLI. Use for Bitmeadow setup, builds and tests, task planning, run logs, generated sources, and cache maintenance.
---

# Use Collider

Read the repository `AGENTS.md` before changing code or running a workflow.

1. On a fresh clone, run `tools/collider setup --install` once. It checks the host against its declared role in `collider/roles.json`, checks out the submodules builds read, installs the `collider` command in `~/.local/bin`, and on Linux installs bubblewrap and the host packages that are missing. A Linux host installs no Swift toolchain, compiler or SDK: every Linux build runs in a root of pinned trees, which Collider assembles in the account from the files `collider/toolchain/linux-environment.lock.json` pins when a task first reads one. Afterwards run `collider` from anywhere inside the clone; it builds Collider from the checkout through Go's build cache. Never run the built executable under `.bitmeadow/bin` directly.
2. Each host builds its own role: macOS builds the macOS role, and Linux x86_64 builds the Linux and Android role. Tasks without a role run on either. A task another role owns is fetched by key from the attested product store that protected-main CI publishes; when no product exists yet, Collider waits for it with `--await` or says it is missing.
3. A Mac whose Xcode differs from its declared role builds under its own toolchain's keys and keeps those results in its local cache. A Linux host has no such difference in what it builds: the distribution and its packages are outside every root, and only a lane that runs on the host itself keys on the host packages it loads. `collider setup` shows each difference and each capability a host lacks. `collider toolchain PROGRAM` runs a program of the Swift toolchain the host builds with, such as `swift-format`.
4. Use `collider plan` before an expensive build: it shows what would be fetched, reused, and executed, and why, without doing any of it.
5. Select the narrowest tasks that answer the question. Use `collider affected --debug` to preview debug selection. Run a named lane for its complete stress coverage.
6. Build actions run offline: a Linux action runs in a sandbox without network access, over its root's trees and the inputs it declares, and sees nothing else of the host. Acquisition owns downloads; never enable networking for a build.
7. Invoke Collider directly in the checkout. Keep its output and exit status intact. Use `collider runs`, `collider logs` and `collider report` for follow-up instead of shell pipelines or wrapper scripts. Start with the log a failure names.
8. Inspect declared reach with `collider graph MODULE [DEPENDENCY] --platform TARGET`. Ask why before guessing. `collider plan` names why each miss reuses nothing (absent, changed, evicted, untrusted) and the first inputs that changed; `collider explain PATTERN` follows a changed key through its producers to the sources, recipe files, arguments, and tools that changed first, and `--from` and `--to` compare two recorded runs or `--results` files. `collider report` accounts for a run's time: each kind of work, the actions by class, the critical path, and what an interrupted run left unknown; given several jobs' run records it joins them by the products they exchanged. When a test lane fails, `collider report --lanes` shows it beside every other execution of the same key, among local runs, the attempts of a hosted run, or a branch's retained runs: a failure and a pass under one key point at the lane or the machine, not at a change.
9. Protected-main CI is the full sweep. Scope local verification to the change with `collider test --changed`, which runs the lanes that cover changed code and lists those it leaves out; `collider affected` shows the same choice without running a test. Add `--debug` while iterating: without optimization an edit compiles several times sooner. Leave it out for a lane that measures time, allocations or frames. Push, read the CI result, and say which tests the local run covered.
10. Iterate on Collider itself with `collider --go-tool test ./...` from `collider/`, which runs Collider's Go tests with the pinned Go toolchain.

Read [references/commands.md](references/commands.md) for exact command, argument, and flag syntax. It is rendered from Collider's command tree.

Regenerate this skill after changing a command or flag:

```sh
collider generate collider-skill
```

Do not edit the files under `.agents/skills/collider` by hand. Change `collider/cmd/collider/skill.go` or the commands and regenerate them; `go test` fails while they differ.
