# Bitmeadow shell

The shell, its PAM helper and original code in this directory are
[GPL-3.0-only](LICENSE). See the [scope](NOTICE). The shared application
frameworks and Wayland client remain under [Apache-2.0](../../LICENSE).

`desktop/shell/` owns the first-party out-of-process desktop shell, built as Collider frameworks. It is a native Swift Wayland client built with BitmeadowUI and contains no JavaScript runtime.

The shell owns bars, lock-screen UI, notifications, application discovery, Linux service projections, and presentation of shell policy. The compositor retains desktop-global input, window, output, and security policy. A private typed session channel publishes policy state without granting the shell a privileged Wayland client identity.

Build, test, and install from the repository root:

```sh
collider build runtime.linux-x86_64
collider test 'core.linux-*'
```

At runtime the supervisor launches `BitmeadowShell` with the session's ordinary `WAYLAND_DISPLAY` and typed capability descriptors. The shell creates one native surface set per output and renders only when state, input, animation, service data, or a presentation deadline demands a frame.
