# Bitmeadow compositor

The compositor program and original code in this directory are
[GPL-3.0-only](LICENSE). See the [scope](NOTICE). The profiling tools in
`tools/` remain under [Apache-2.0](../../LICENSE), as do the session
integration files in [`desktop/session/packaging/`](../session/packaging/).

This directory owns the Linux Wayland/DRM render server, built as Collider frameworks and the `BitmeadowCompositor` executable.

Its modules contain Wayland protocol dispatch, input and window policy, DRM/KMS presentation, and the renderer integration. `Sources/BitmeadowCompositor` contains the thin `BitmeadowCompositor` executable entry point. The compositor links no shell product code.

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
