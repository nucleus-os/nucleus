# Noctalia parity inventory

## Invariant

Parity means a person who uses Noctalia daily can do the same things in
`bitmeadow-shell`. It is a statement about capability. Bitmeadow implements each
capability natively in Swift and BitmeadowUI, on the Bitmeadow compositor's
[protocol boundary](../compositor/shell-agnostic-compositor-architecture.md),
with its own design, defaults and visual identity. No Noctalia code, asset,
configuration format or runtime enters the repository.

This inventory compares Noctalia 5.7.0 (`e5c771ee5`, 2026-12-11) with
`bitmeadow-shell` at `aad996b1` (2026-12-12). Both sides were read from source.
Every gap names the plan that closes it. The
[shell execution order](../../README.md#desktop-shell-parity) sequences those
plans.

## What the shell does today

| Area | State at `aad996b1` |
| --- | --- |
| Bar | One bar per output on the top edge, 28 logical pixels, opaque. The widget list is fixed in code: taskbar, clock, battery. Nothing about it is configurable and nothing on it opens a panel. |
| Taskbar | One text button per foreign toplevel. A click activates. No icons, grouping, per-output filter, pinning or context menu. |
| Clock | Time only, locale hour cycle. No date, format or action. |
| Battery | Drawn cell, percentage and a time-remaining tooltip from the UPower display device. `BatteryPanel` is built and never presented. |
| Wallpaper | One image from `nucomp session --wallpaper`, scaled to cover, the same on every output. A change needs a session restart. |
| Notifications | `NotificationService` and its list surface exist, but no source is attached and nothing owns `org.freedesktop.Notifications`, so no notification is ever shown. |
| Feedback surface | The hotkey reference sheet and the compositor-offered window menu. |
| Lock | `ext-session-lock` surface per output with a password field, authenticated by `BitmeadowShellPamHelper`. The only trigger is the idle timeout. |
| Launcher | `LauncherService` launches applications named by a `launch` bind. There is no launcher surface. |
| Configuration | The shell projection carries the displayed binds, `shell.cursor_theme` and `shell.idle_timeout_seconds`. |
| Control | Every `nucomp msg` request goes to the session or the compositor. None reaches the shell. |
| Transient surfaces | No panel host, and the client stack cannot parent a popup to a layer surface. BitmeadowUI's `Menu`, `Popover` and `SelectControl` cannot open from a shell surface. |
| System services | UPower's display device and portal appearance settings. The session owns the accessibility bus name. The shell has no general service export or name lifecycle API. |
| Accessibility | The AT-SPI bridge exports the shell's BitmeadowUI tree. |

## Where Bitmeadow is already ahead

Keep these through every parity change.

- **Accessibility.** The shell exports an AT-SPI tree. Noctalia has keyboard
  navigation and scale settings and no accessibility tree.
- **Night light.** The compositor shifts each output's white point after
  color conversion and captures stay unshifted. Noctalia sets gamma ramps
  from the shell.
- **Capture.** The compositor copies output and window frames and records
  presented output frames. Portal sharing, the picker, indicator, exclusion
  and encoded recording remain in the [screen capture plan](../screen-recording-plan.md).
- **Authority.** Only the supervised shell connection receives the virtual
  keyboard and pointer globals. The compositor matches global shortcuts.
  The supervisor restarts a failed shell without losing clients.
- **Rendering.** Demand-driven Vulkan presentation with client-owned DMA-BUF
  buffers. Noctalia renders with OpenGL ES 2.0.

## Gaps

`Absent` means no implementation exists. `Partial` names what does.

### Surfaces and hosting

| Capability in Noctalia | Bitmeadow | Owner |
| --- | --- | --- |
| Panel framework: panels attached to the bar or floating, one active panel, outside-press and Escape dismissal, keyboard modes, reveal animation, content-driven height | Absent | [Surface hosting](shell-surface-hosting-plan.md) Phase 1 |
| Context menus, dropdowns, nested submenus, tooltips with delay | Absent in the shell; the controls exist in BitmeadowUI | Surface hosting Phase 2 |
| Toast stack, OSD, centered modal panels, fullscreen interactive overlays, focused-output targeting | Partial: one rebuilt notification surface and the feedback surface | Surface hosting Phase 3 |
| File, color and glyph picker dialogs for the shell's own use | Absent | [Settings application](shell-settings-application-plan.md) Phase 1 |

### Configuration, control and automation

| Capability in Noctalia | Bitmeadow | Owner |
| --- | --- | --- |
| About 25 configuration sections covering every surface, with live reload and validation diagnostics | Partial. Two shell keys, directory watching and validation exist | [Configuration and control](shell-configuration-and-control-plan.md) Phase 4 and each consuming phase |
| Per-monitor overrides for bars, dock, wallpaper, brightness, notifications and OSD | Absent | Configuration and control Phase 4 and each consuming phase |
| Settings written back from the interface and by `config-set` | Partial. Elevated whole-document replacement exists | Configuration and control Phase 1 for key edits and Phase 3 for client proposals |
| State kept apart from configuration: usage counts, pins, history, last selections | Absent | Configuration and control Phase 2 |
| 122 IPC commands for surfaces, media, system controls, session and theme | Absent for the shell. 17 session and compositor commands exist | Configuration and control Phase 3 and each command's consumer |
| Global shortcuts as compositor binds that call IPC | Partial. Binds reach the shell for `launch` and the hotkey sheet only | Configuration and control Phase 3 |
| Global offline mode for shell network requests | Absent | Configuration and control Phase 4 |
| Hooks for wallpaper, theme, lock, power, network and battery events | Absent | Configuration and control Phase 5 |
| Configurable in-shell navigation chords and readline editing | Absent | Configuration and control Phase 5 |

### System services

| Capability in Noctalia | Bitmeadow | Owner |
| --- | --- | --- |
| Owned bus names, exported objects, agents | Partial. The session requests `org.a11y.Bus` and exports an object | [System services](shell-system-services-plan.md) Phase 1 |
| Secret Service client for network, calendar and store keys | Absent | System services Phase 1 |
| UPower devices, peripherals, health, charge thresholds, keyboard backlight | Partial: display device only | System services Phase 2 |
| power-profiles-daemon | Absent | System services Phase 2 |
| logind lock, sleep, inhibitors, brightness and power actions | Absent | System services Phase 2 |
| AccountsService name and avatar | Absent | System services Phase 2 |
| PipeWire sinks, sources, per-application streams, routing, default device, overdrive, spectrum capture, sound playback | Absent | System services Phase 3 |
| NetworkManager Wi-Fi, wired, VPN, enterprise authentication, secret agent; ModemManager; rfkill | Absent | System services Phase 4 |
| BlueZ adapter and devices, pairing agent, device batteries | Absent | System services Phase 5 |
| MPRIS players, metadata, art, seek, shuffle, repeat | Absent | System services Phase 6 |
| StatusNotifierItem watcher and host, dbusmenu | Absent | System services Phase 6 |
| Backlight and DDC/CI brightness per display | Absent | System services Phase 7 |
| Keyboard layout names, active layout and switching; lock-key state | Absent: the compositor publishes neither | System services Phase 7 |
| Workspaces | Absent in the shell; the compositor serves `ext-workspace` | System services Phase 7 |
| CPU, memory, disk, network, temperature and GPU statistics | Absent | System services Phase 8 |
| Microphone, camera and screen-capture indicators | Absent | System services Phase 8 |
| Per-application screen time | Absent | System services Phase 8 |

### Bar, widgets and tray

| Capability in Noctalia | Bitmeadow | Owner |
| --- | --- | --- |
| Any number of named bars on any edge, three lanes, per-monitor overrides | Absent: one fixed top bar | [Bar and widgets](shell-bar-and-widgets-plan.md) Phase 1 |
| Taskbar with icons, pinned applications, grouping, workspace and output filters, context menu, middle-click close | Partial: activate only | Bar and widgets Phase 2 |
| Workspaces, active window, clock formats and time zones | Partial: time only | Bar and widgets Phase 2 |
| Volume, network, Bluetooth, brightness, media, battery, power profile, keyboard layout, lock keys, night light, caffeine, privacy, notifications, system monitor | Partial: battery | Bar and widgets Phase 3 |
| Tray with icons, attention state, menus, filtering, pinning and a drawer | Absent | Bar and widgets Phase 3 |
| Launcher, clipboard, wallpaper, session and control center buttons | Absent | Bar and widgets Phase 3 |
| Settings button | Absent | Settings application Phase 2 |
| Nine bindable gestures per widget including back and forward, dead-zone actions, click-through | Absent | Bar and widgets Phase 4 |
| Auto-hide, smart hide, peek on workspace switch | Absent | Bar and widgets Phase 4 |
| Floating bars, per-corner radius, opacity, compositor blur, capsules, capsule groups, accordion and peek | Absent | Bar and widgets Phase 4 |
| Custom button, text, spacer, audio visualizer, weather, theme mode, screenshot and color picker widgets; per-widget font, scale and color | Absent | Bar and widgets Phase 5 |

### Control center

| Capability in Noctalia | Bitmeadow | Owner |
| --- | --- | --- |
| Shortcut tiles: Wi-Fi, Bluetooth, night light, do not disturb, dark mode, caffeine, mute, microphone, power profile and more | Absent | [Control center](shell-control-center-plan.md) Phase 1 |
| User card with avatar, uptime and session button | Absent | Control center Phase 1 |
| Audio, display, power, network and Bluetooth tabs | Absent | Control center Phase 2 |
| Media, notification history, calendar, system and screen-time tabs | Absent | Control center Phase 3 |
| Weather module | Absent | Calendar and weather Phase 2 |

### Notifications and OSD

| Capability in Noctalia | Bitmeadow | Owner |
| --- | --- | --- |
| Notification server with actions, activation tokens, inline reply, images, urgency and categories | Partial: the store models these; nothing feeds it | [Notifications and OSD](shell-notifications-and-osd-plan.md) Phase 1 |
| Toasts: six positions, stacking, queue, countdown paused on hover, reply field | Partial: an unfed card list on the first output | Notifications and OSD Phase 2 |
| Encrypted history, unread count, grouping, retention | Absent | Notifications and OSD Phase 3 |
| Do not disturb, per-application rules, notification sounds | Absent | Notifications and OSD Phase 3 |
| OSD for volume, microphone, brightness, keyboard backlight, media, lock keys, layout, power profile, night light, radios and custom values | Absent | Notifications and OSD Phase 4 |

### Launcher and clipboard

| Capability in Noctalia | Bitmeadow | Owner |
| --- | --- | --- |
| Application index with keywords, categories, desktop actions, origin, terminal applications | Partial: name, exec, icon and categories, scanned once | [Launcher and clipboard](shell-launcher-and-clipboard-plan.md) Phase 1 |
| Fuzzy ranking with usage frequency and recency | Absent | Launcher and clipboard Phase 1 |
| Launcher surface: search, list or grid, pinned, recent, categories, keyboard model | Absent | Launcher and clipboard Phase 2 |
| Providers: calculator, emoji, panels, windows, session, wallpaper, dmenu | Absent | Launcher and clipboard Phase 3 |
| Clipboard history of text and images, pinning, search, encrypted storage, password-manager exclusion, paste back | Absent | Launcher and clipboard Phase 4 |
| Disable history independently of live copy and paste and keeping the current selection after source exit | Absent | Launcher and clipboard Phase 4 |

### Lock, idle and session

| Capability in Noctalia | Bitmeadow | Owner |
| --- | --- | --- |
| Lock on command, on logind's signal and before sleep | Absent: idle only | [Lock, idle and session](shell-lock-idle-and-session-plan.md) Phase 1 |
| Lock screen with clock, user, wallpaper background, media, layout and Caps Lock warning | Partial. Password field and status line | Lock, idle and session Phase 2 |
| Confirmed lock-screen power actions | Absent | Lock, idle and session Phase 5 |
| Fingerprint through fprintd, passwordless grace period | Absent | Lock, idle and session Phase 3 |
| Ordered idle behaviors: fade, lock, screen off, suspend, command | Partial: one timeout that locks | Lock, idle and session Phase 4 |
| `org.freedesktop.ScreenSaver` inhibition, caffeine | Partial: inhibition, no caffeine | Lock, idle and session Phase 4 |
| Session menu with countdown; lock, log out, suspend, reboot, firmware, shut down, custom | Absent | Lock, idle and session Phase 5 |
| polkit authentication agent | Absent | Lock, idle and session Phase 5 |

### Wallpaper and theming

| Capability in Noctalia | Bitmeadow | Owner |
| --- | --- | --- |
| Wallpaper per monitor, six fill modes, solid colors, live change | Partial: one image, cover | [Wallpaper](shell-wallpaper-plan.md) Phase 1 |
| Twelve transitions | Absent | Wallpaper Phase 2 |
| Directories, light and dark sets, timed rotation, favorites | Absent | Wallpaper Phase 3 |
| Wallpaper picker panel | Absent | Wallpaper Phase 4 |
| Blurred backdrop for the compositor's overview | Absent | Wallpaper Phase 5 |
| Light, dark and scheduled mode; scale, radius, motion, shadow and transparency settings | Partial: portal appearance settings are read; the lock screen hardcodes colors | [Theming](shell-theming-plan.md) Phase 1 |
| Dark mode and accent reaching applications | Absent | Theming Phase 2 |
| Built-in, custom and wallpaper-derived palettes | Partial: a 16-role palette type | Theming Phase 3 |
| Templates that theme terminals, GTK, Qt and editors | Absent | Theming Phase 4 |

### Dock and window navigation

| Capability in Noctalia | Bitmeadow | Owner |
| --- | --- | --- |
| Dock with pinned and running applications, indicators, magnification, menus, reorder, auto-hide | Absent | [Window navigation](shell-window-navigation-plan.md) Phase 1 |
| Window switcher with thumbnails, recency order, hold-to-cycle | Absent in the shell and the compositor | Window navigation Phase 2 |
| Hot corners and rounded screen corners | Absent | Window navigation Phase 3 |
| Type-to-launch from the compositor's overview | Absent; the compositor has overview gesture state and presents nothing | Window navigation Phase 4 |

### Information, capture and tools

| Capability in Noctalia | Bitmeadow | Owner |
| --- | --- | --- |
| Weather with forecast | Absent | [Calendar and weather](shell-calendar-and-weather-plan.md) Phase 2 |
| CalDAV, ICS and local calendars, reminders | Absent | Calendar and weather Phases 3 and 4 |
| Screenshots of a region, window or output | Planned | [Screen capture](../screen-recording-plan.md) Phase 6 |
| Color picker with a loupe; JPEG and WebP output; pipe to a command | Absent | [Capture tools](shell-capture-tools-plan.md) Phase 1 |
| Annotation editor | Absent | Capture tools Phase 2 |

### Settings, extensions and languages

| Capability in Noctalia | Bitmeadow | Owner |
| --- | --- | --- |
| Settings window with search, 25 sections, bar editor, setup wizard, export and support report | Absent | [Settings application](shell-settings-application-plan.md) |
| Plugins: bar widgets, panels, tiles, launcher providers, desktop widgets, layers and services with a declarative UI and a store | Absent | [Extensions](shell-extensions-plan.md) |
| Desktop widgets and lock-screen widgets with an editor | Absent | [Desktop widgets](shell-desktop-widgets-plan.md) |
| 30 translations, plural forms, right-to-left layout, date format tokens | Absent: every shell string is an English literal | [Localization](shell-localization-plan.md) |

## Deliberate differences

Bitmeadow does not plan these. Each states what would reopen it.

| Noctalia | Bitmeadow position | Reopen when |
| --- | --- | --- |
| Backends for Hyprland, niri, Sway, Mango, KDE, labwc and dwl | The shell speaks standard Wayland protocols and the Bitmeadow control protocol. | `bitmeadow-shell` becomes a supported shell on another compositor. |
| TOML files merged from several directories, includes and profiles | One JSON document owned by the [configuration service](../compositor/compositor-configuration-system.md). | The configuration system changes its document model. |
| wpa_supplicant and iwd network backends | NetworkManager is required for network control. | A supported distribution ships without it. |
| IP geolocation, external-IP lookup, telemetry and catalogs served from Noctalia's API | Location comes from GeoClue or a stated position. The shell sends no telemetry. Reports the user agrees to send belong to the separate [reporter](../desktop-reporting-plan.md). | Never for telemetry in the shell; a location source needs a privacy review. |
| Night light and color temperature through `wlr-gamma-control` | The compositor owns night light. | Not reopened. |
| Google Calendar through Noctalia's OAuth relay | Not planned until Bitmeadow registers its own OAuth client. | The client exists. |
| Trusted in-process Luau plugins without a permission model | Extensions run outside the shell's trusted process; the runtime is chosen in the [extensions plan](shell-extensions-plan.md). | Decided there. |
| Greeter appearance synchronization | No Bitmeadow greeter exists. | A greeter becomes a product. |
| EasyEffects profile switching, Firefox Pywalfox host, community template and palette stores | Extension territory. Firefox follows the Settings portal. | The extensions plan reaches distribution. |
| Per-widget `ddcutil` and `systemctl` subprocesses | Adapters speak DDC/CI and logind directly. | Not reopened. |

## Compositor overview

[Compositor navigation Phase 5](../compositor/compositor-navigation-plan.md#phase-5--navigate-windows-and-spaces)
owns the windows and spaces overview. Complete wallpaper Phase 5 for
the backdrop and window navigation Phase 4 for type-to-launch there.
Both remain outside the frozen Swift and NitroUI comparison.

## Reopening condition

Repeat this inventory when Noctalia publishes a new major version, when a
parity plan closes, and before the
[NitroUI decision](nitroui-shell-plan.md) compares feature parity. Remove
each row when its owning phase demonstrates the capability. Split a row
if consumers land in different phases. Keep outstanding overview and
post-decision rows through native qualification. Delete the document
when no gap remains.
