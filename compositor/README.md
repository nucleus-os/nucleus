# Nucleus compositor

The compositor program and original code in `compositor/` and
`compositor-core/` here are [GPL-3.0-only](LICENSE). See the [scope](NOTICE).
The session integration files in `packages/` and the profiling tools in
`tools/` remain under [Apache-2.0](../LICENSE).

The compositor directories own the Linux Wayland/DRM render server, built as Collider frameworks and the `NucleusCompositor` executable.

`compositor-core/` contains Wayland protocol dispatch, input and window policy, DRM/KMS presentation, and the renderer integration. `compositor/` contains the thin `NucleusCompositor` executable entry point. The compositor links no shell product code.

The shell is an ordinary out-of-process Wayland client. Desktop-global policy remains in the compositor; bars, lock UI, notifications, application discovery, and service presentation remain in the shell.

Build and test through Collider from the repository root:

```sh
collider setup
collider build runtime.linux-x86_64
collider test 'core.linux-*' 'gpu-*'
```

Hardware-facing execution uses the complete session from a free virtual terminal or display-manager session:

```sh
collider run
collider run --profile --seconds 20
collider run --vk-validation
```

Do not start the compositor inside an existing graphical session: it owns the DRM seat.
