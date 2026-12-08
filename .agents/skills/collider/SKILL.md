---
name: collider
description: Build, test, inspect, and operate the Nucleus repository with its Collider CLI. Use for Nucleus bootstrap, component builds and tests, task-graph inspection, run logs, cache maintenance, and SDK generation.
---

# Use Collider

Read the repository `AGENTS.md` before changing code or running a workflow.

1. On a fresh clone, run `./collider-setup.sh` once to provision dependencies and install the `collider` launcher.
2. After setup, invoke `collider` from anywhere inside the clone. Never invoke the built executable directly and never source `tools/host-env.sh` for normal Collider usage.
3. Each host plans and builds its own role: macOS builds the macOS role natively, and Linux x86_64 builds the Linux and Android role natively. A task that belongs to the other role is fetched by identity from the attested product store that protected-main CI publishes; when no product exists yet, the run says so instead of building it.
4. Select the narrowest component or task surface that satisfies the request. Use `--dry-run` before an expensive build when task selection or cache state is uncertain.
5. Let Collider own persistent workspaces, cancellation, logs, and cleanup.
6. Keep build actions offline: Linux build commands run in a network namespace. Acquisition tasks own downloads and dependency resolution; retry an intermittent download instead of reducing package-manager concurrency or enabling networking for a build.
7. Inspect durable execution state with `collider runs` and `collider logs`; use the run or task log named by a failure before changing behavior.
8. Preserve the build graph's incremental contract. Use `--rebuild` only when the user requests a forced rebuild or the declared outputs cannot establish the required state.
9. Protected `main` CI is the verification sweep: `collider verify all` plans the complete build and test closure once on each pushed revision, so a local component gate repeats it and contends for the single host execution admission. Scope local verification to the change, then push and read the CI result, and say which tests the local run covered. Iterate on Collider's own host Swift code with `swift test --package-path collider --filter <pattern>`, which needs neither the task graph nor the build store; that is the one place a package's tests run outside Collider, and it never invokes the built Collider executable. That code is two packages and this runs the tests of one, because SwiftPM does not run a dependency package's tests: reach `collider/engine/Tests` with `swift test --package-path collider/engine`. Run both before reporting that the host tests pass, and say which package a count covers. Run every other test that needs the graph -- Linux lanes, `gpu-headless`, `gpu-drm`, `loader`, `android`, `cef`, release gates, and anything consuming a Swift SDK, native SDK, or image the graph produces -- as `collider test <selection> --filter <pattern>`. A filtered run is a distinct task from the unfiltered one, so it never records the full gate as satisfied.

Read [references/commands.md](references/commands.md) when exact command, argument, option, or subcommand syntax is needed. That reference is generated from Swift Argument Parser's structured representation of the current Collider command tree.

Regenerate this skill after changing Collider command grammar:

```sh
collider skill generate collider
```

Verify every managed skill against its authoritative source. This uses host networking for upstream-backed skills:

```sh
collider skill verify
```

Do not edit generated files under `.agents/skills/collider` by hand. Change `ColliderSkillDocumentation` and regenerate them.
