# Shell control center plan

Status: active. Phases 1 and 2 land with Phase 3 of
[bar and widgets](shell-bar-and-widgets-plan.md), whose widgets open these
modules as their panels.

## Invariant

A module is one view over one service projection. The same module is
presented alone, as the panel of its bar widget, and composed with others
in the control center. No module exists twice and none talks to a service
except through its projection's commands.

The control center follows macOS Control Center: a grid of modules that
toggle in place and expand into detail. Noctalia arranges the same controls
as a tabbed dashboard. Parity is the set of controls, and every control in
the [inventory](noctalia-parity-inventory.md#control-center) has a module.

A control shows the value the user asked for while the service works, then
the value the service accepted. A reply older than the latest request never
changes what is shown.

## Phase 1 — Module host and quick toggles

Add the control center panel and its module host: a grid, expansion of one
module into detail with a way back, keyboard traversal between and within
modules, and a `present` command that opens straight to a named module.

Add the toggles: Wi-Fi, Bluetooth, do not disturb, night light, caffeine,
dark mode, output mute, microphone mute, power profile and keyboard layout.
Each toggles on activation and opens its detail on the secondary action.
`shell.control_center` states which toggles appear and in what order.

Add the user card: avatar and name from AccountsService, uptime, and the
session menu button.

Gate: fixtures toggle each control with its service healthy, slow and
absent; open the center to each module by command; and traverse it by
keyboard and through the accessibility tree.

## Phase 2 — Hardware modules

- **Audio.** Output and input sliders and mute, the default device pickers,
  each application stream with volume, mute and device, and the overdrive
  ceiling.
- **Display.** A brightness slider per display with its name, and the night
  light control from native shell completion Phase 1.
- **Power.** Charge, state, time and rate; health against design capacity;
  the profile selector with its hold or degraded reason; the charge
  threshold; and peripheral batteries.
- **Network.** The radio switch, scan, the access point list with strength
  and security, connect with a password or enterprise credentials,
  disconnect, forget, wired and cellular state, and VPN connections.
- **Bluetooth.** The adapter switch, discoverable state, connected, paired
  and available devices, pairing with its confirmation or code, trust and
  forget.

Gate: a slider drag with delayed, rejected and reordered replies ends at
the accepted value; a password prompt survives its network disappearing; a
pairing request arriving with the center closed presents its prompt; every
list stays correct across a service restart.

## Phase 3 — Information modules

- **Media.** The active player and a player switcher, artwork, title,
  transport, seek, shuffle and repeat.
- **Notifications.** History from
  [notifications](shell-notifications-and-osd-plan.md) Phase 3, grouped by
  application, with filters, actions, reply, dismissal and clear.
- **Calendar.** A month grid with week numbers and navigation. Events
  arrive with [calendar and weather](shell-calendar-and-weather-plan.md).
- **Weather.** Current conditions and forecast, from the same plan.
- **System.** Host, kernel, processor and graphics names, uptime, load,
  memory, and graphs of processor, graphics and network use.
- **Screen time.** Use per application today and over recent days.

Gate: each module shows its unavailable state when its projection has none,
makes no wakeups while the center is closed, and passes keyboard and
accessibility traversal at fractional scale. Record the module rule in
[shell architecture](shell-architecture.md).
