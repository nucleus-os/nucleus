# Wayland server qualification

The Swift Wayland server is qualified by what independent clients observe
through its socket. Each required behavior names the test that holds its
evidence, and each test runs on a machine that has the application. A
behavior without a running test is listed as [open](#open-evidence) with
the condition that closes it. [Swift Wayland architecture](swift-wayland-architecture.md)
owns the rules these checks exercise. [Render benchmarking](../../graphics/render-benchmarking.md#wayland-protocol-measurements)
owns the measurement procedure and its results.

## Regression checks

Run these after a change to the wire codec, the server, generated dispatch
or the compositor's protocol handlers.

```sh
collider build wayland.generated-check
collider test 'wayland-generator.*' 'WaylandWireTests.*' 'WaylandServerTests.*' \
  'WaylandLoopbackTests.*' 'CompositorWaylandRuntimeTests.*' 'libwayland-*' \
  'CompositorInputTests.*' 'CompositorXwaylandTests.*'
collider test 'session-kms*'
```

Run `collider --go-tool test ./...` from `collider/` after a change to the
generator's build. Hosted CI runs the same suites with the address,
undefined-behavior and thread sanitizers on every pushed revision. The
compositor executable depends on `libwayland-client` alone: it names no
`libwayland-server` library and leaves no server call unresolved.

The session lane passed all 69 tests on an RTX 4090 presenting to the
virtual display.

## Service under load

`WaylandDeliveryTests` holds a foreground client that reads the keyboard,
presents and captures while other connections misbehave. The virtual
lane runs 50 cycles of each case. `session-seat.linux-x86_64` runs 1,000
of the writer, reader and pool cases on the machine's own display and
[measures](../../graphics/render-benchmarking.md#wayland-session-delivery) them.

| Pressure | Required observation | Evidence |
| --- | --- | --- |
| A writer flooding 1,024 requests a cycle | The foreground client presents every cycle | `inputPresentationAndCapture(loaded:)` |
| Missing request arguments and unknown opcode | Close the offender and check keyboard, alternating pixels, presentation and sync on an existing connection | `aRejectedPeerLeavesTheForegroundClientResponsive` |
| A reader that never drains its socket | The server closes it at its 32 KiB output limit and the next one connects | The same test requires at least one replacement |
| A pool descriptor sent a cycle ahead of its request | The right is held and consumed in order | The same test |
| Connections past the display's limit | Each is closed at once, served clients keep their input, and a connection is admitted again after the others leave | `connectionsPastTheDisplaysLimitAreClosedWhileOthersAreServed` |
| Full 4K images and 64-row updates | Every image shows, and only the changed rows change | `fullImage(width:)`, `changedRows` |

The socket fixtures in `WaylandServerTests` exercise both sides of every
other limit with reduced budgets, and return every charge after the last
use.

### Observed peaks

The compositor logs each account's highest charge at shutdown as
`shutdown: Wayland peak charges`. One run of the client matrix, the X
tests and the delivery tests gave these, the highest of 30 sessions.

| Account | One connection | Limit | Display | Limit |
| --- | ---: | ---: | ---: | ---: |
| Connections | 1 | 1 | 7 | 256 |
| Buffered input bytes | 8,192 | 32,768 | 49,152 | 4 MiB |
| Buffered output bytes | 32,768 | 32,768 | 40,960 | 4 MiB |
| Rights | 12 | 64 | 13 | 512 |
| Registries | 15 | 64 | 19 | 1,024 |
| Retained advertisements | 720 | 4,096 | 916 | 65,536 |
| Object slots | 7,648 | 16,384 | 8,928 | 262,144 |
| Pending callbacks | 4 | 2,048 | 4 | 32,768 |
| Presentation feedback | 6 | 2,048 | 6 | 32,768 |
| Configure records | 4 | 1,024 | 7 | 16,384 |
| Region fragments | 5 | 16,384 | 5 | 262,144 |
| Retained commits | 11 | 256 | 11 | 4,096 |
| Selection transfers | 1 | 64 | 1 | 512 |
| Declared pool bytes | 1 GiB | 16 GiB | 1 GiB | 64 GiB |
| Snapshot bytes | 95 MiB | 256 MiB | 95 MiB | 1 GiB |
| Idle snapshot slots | 6 | 64 | 6 | 512 |
| SHM operations | 8 | 8 | 8 | 64 |

Three accounts reach a limit. The blocked reader fills its output queue,
which is the case that limit exists for; no other client buffered more
than 4,144 bytes. Every session reaches eight SHM operations, and no
client was closed for it. The pressure peers account for the object
slots; no application held more than 160.

The pool limit changed on this evidence. foot declares 512 MiB, mostly
holes, for the pool behind each scrolling buffer and holds the old pool
and the new one across a resize. A limit of 512 MiB a connection closed
it on its first resize. Declared size is not memory the display holds: the
display maps no client pool, and each pool already takes one of its
connection's 64 rights.

## Client matrix

`ClientCompatibilityTests`, `ToolkitTests`, `DesktopApplicationTests` and
`XwaylandTests` in the session lane hold these observations. Those of the
browsers, the toolkits, GTK 4, the editors and the file manager hold both as
Wayland and as X clients, except the drag from Chrome into Ghostty.

Two drags between X clients fail between the clients themselves: Qt gives GTK 4
nothing, since GTK asks without the time of the drop, and Chrome finds no X
window that opened after its first drag.

| Peer | Client | Observed | Test |
| --- | --- | --- | --- |
| Chromium and Gecko | Chrome 159 and Firefox 162, not as a snap | Each maps, reads the keyboard, copies to an application focused afterwards | `aBrowserReadsTheKeyboardAndCopiesToAnotherApplication` |
| | | Has the pointer where the display shows it, at scales 1 to 2 | `aBrowserHasThePointerWhereItIs` |
| | | Takes a click on an entry of a page's menu | `aBrowserTakesAClickInAMenu` |
| | | Opens at scale 1.5 on such an output, fills a tile, and fills its frame on the other output once its own is unplugged | `aBrowserFollowsATileAFractionalScaleAndItsOutputGoing` |
| | | Goes fullscreen at its own request and comes back to its frame, maximized if it was | `aBrowserGoesFullscreenAtItsOwnRequestAndBack` |
| Chromium | Chrome 159 | Text dragged from its page drops into a terminal, and the next click lands | `textDraggedFromChromeDropsIntoGhostty` |
| GTK | GTK 4 through Python | Takes clicks in its menus, and a press off them closes them | `gtkTakesClicksInItsMenus` |
| | | A dialog opens over its window with the keyboard, and closing it gives the keyboard back | `aDialogTakesTheKeyboardAndGivesItBack` |
| Input method | IBus 1.5.34 with an engine of the test's, typing into GTK 4, Chrome and Firefox | Hands on the keys it has no use for; its candidates show at the text, follow it, and one is picked by key and by click | `anInputMethodOffersCandidatesAtTheText` |
| GTK | Ghostty 1.4.1 | Shows its color and reads the keyboard; follows a tile, a fractional scale and its output going | `ghosttyDrawsThroughGTKAndReadsTheKeyboard`, `ghosttyFollowsATileAFractionalScaleAndItsOutputGoing` |
| Qt | Qt 6.11 Widgets | Draws through shared memory, reads the keyboard, copies to another application | `aQtApplicationReadsTheKeyboardAndCopiesToAnotherApplication` |
| Toolkits | GTK 4, Qt Quick 6.11, Chrome 159 and Firefox 162 | A dialog opens over its window, takes a word and gives the keyboard back, twice over | `aDialogAsksForAWord` |
| | | A page goes down and back with the wheel, follows two fingers on a touchpad, stops with them and glides after a flick. Qt Quick glides on a touchpad only as an X client | `aPageScrolls` |
| | | An image copied in any of them pastes in every other | `anImageCopiedInOneToolkitPastesInTheOthers` |
| | | A word dragged from each drops on every one of the other windowing system, and from an X client on other X clients, the one raised last. Scales 1 and 1.5 | `aWordDraggedDropsOnOtherToolkits` |
| | | Types by a second layout after a switch, joins an accent with its letter, and repeats a held key until it is let go | `keysTypeAsTheirLayoutSays` |
| Touch and pen | GTK 4, Chrome 159 and Firefox 162 | A finger taps where the mouse clicks, once and twice, and two fingers zoom. An X client's touch lands up to two pixels short, rounded down by Xwayland and the browser | `fingersTapAndSpread` |
| | | A pinch on a touchpad zooms. Chrome as an X client ignores one | `aTouchpadPinchZooms` |
| | | A pen presses as hard as its tip. GTK as an X client takes it for a mouse | `aPenPressesAsHardAsItsTip` |
| | | A finger drags the window by its titlebar, whichever side draws it, and taps in it afterwards. Firefox as an X client asks for no drag by touch | `aFingerDragsAWindow` |
| | | The mouse drags the window off a tile and out of maximized: it gets back its size under the pointer. A click leaves it | `aDragTakesAWindowOffItsLayout` |
| | | A pen drags the window by its titlebar | `aPenDragsAWindow` |
| Video | Chrome 159 and Firefox 162, on Wayland and X | The display stays on while a video plays, and goes idle once it is paused. Firefox holds it on only for a video with a sound track | `aPlayingVideoKeepsTheSessionAwake` |
| | | An application that dies without taking its request back holds the display on no longer | `aRequestEndsWithItsApplication` |
| Editors | VS Code 1.117 and LibreOffice Writer 26.8 with its GTK 3 interface | Each saves typed text from its File menu by key, and opens a file named in its dialog | `anEditorSavesFromItsMenuAndOpensFromADialog` |
| File manager | Nautilus 51 | Makes a folder named in its dialog, and opens it | `aFileManagerMakesAndOpensAFolder` |
| Shared memory | foot 1.27 | Shows its color and reads the keyboard; scrolls 20,000 lines and survives three resizes | `footDrawsThroughSharedMemoryAndReadsTheKeyboard`, `footScrollsAndResizesThroughItsSparsePools` |
| Vulkan | vkcube 1.4.341 | Presents through its driver's swapchain at the output's refresh | `vkcubePresentsThroughAVulkanSwapchainAtItsOutputsRefresh` |
| SDL | SDL 3.4.14 `testvulkan` | Presents at the refresh, fills the output at its own request, and is fullscreen and presenting after a minimize and restore | `anSDLProgramGoesFullscreenAndResumesAfterItIsMinimized` |
| Pointer capture | SDL 3.4.14, on Wayland and X | Reads motion without end, has the pointer where it counted it afterwards, keeps the pointer in its window up to the edges, and loses it to a window opened over it | `anSDLProgramTakesThePointer` |
| | Chrome and Firefox, on Wayland and X | A page locks the pointer at a click, reads motion wider than the display, and Escape ends it | `aBrowserGivesAPageThePointer` |
| Xwayland | xterm 411 on Xwayland 24.1 | Draws, reads the keyboard and opens where a native window would | `xtermDrawsThroughXwaylandAndReadsTheKeyboard` |
| | | A window that sizes itself takes its frame with it | `anXClientResizingItsOwnWindowIsFollowedByItsFrame` |
| | kitty 0.48 as an X client | 160 KiB of clipboard crosses whole in each direction | `theClipboardCrossesBetweenXAndWaylandClients` |
| | | With the X server killed its window leaves, a Wayland client keeps the keyboard, and the next X client starts the server again | `theXServerStartsAgainAfterItExits` |
| | | A window larger than its work area is sized to it on its resize steps | `anXWindowLargerThanItsWorkAreaIsFittedToIt` |
| Layer shell | fuzzel 1.12 | Takes the keyboard on a layer surface, prints the entry typed, gives the keyboard back | `fuzzelTakesTheKeyboardOnALayerAndGivesItBack` |
| Screen capture | grim 1.5 | Captures an output at its size, showing what it shows | `grimCapturesWhatAnOutputShows` |
| Session lock | swaylock 1.8.6 | Covers both outputs, keeps typing from the window beneath, stays through an output being unplugged, and unlocks | `swaylockHoldsTheSessionThroughAnOutputGoing` |
| Security context | Flatpak 1.18.4 | A sandboxed client sees no privileged global, is refused a bind of the screen capture global, and unconfined clients afterwards see what they saw before | `aFlatpakSandboxSeesNoPrivilegedGlobals` |

The runtime suite holds the cases a real client cannot be made to
produce. `SecurityContextTests` ends confinement with its connection and
lets revocation win over a queued one. `WaylandRuntimeReleaseTests`
closes a listening security context at release. `InputTests` moves the
cursor plane with a titlebar drag. `WaylandProtocolConformanceTests`
constructs a window on a surface that committed with nothing attached and
refuses one over a buffer.

### What these clients required

Each of these closed or broke a real application before its test existed.
The owning rule is in [the compositor architecture](../compositor/shell-agnostic-compositor-architecture.md).

- A client learns the selection as it takes keyboard focus.
- A focused client sets the selection without a serial the compositor
  recognizes; an unfocused one needs a button or touch serial.
- A client sets the source that is the selection again to announce types it
  has added. GTK 3 does so at every copy, and Firefox with it.
- A lock surface is a window, takes the keyboard, and stays its client's
  object to destroy after its output leaves.
- A toplevel that ignores its configured bounds is sized to its work area
  as it maps. An X window is too, on the steps its size hints give.
- An X window's content is the size its surface commits, and a client that
  sizes its own window takes its frame with it.
- An X client reads what the window manager supports once, as it starts, so
  the X server admits none before all of it is published. GTK 3 offers no
  fullscreen otherwise.
- A window opens maximized or fullscreen when its client asked for that
  before mapping it, as Firefox does on a small display. On Wayland it
  opened small in the corner first, and restoring put it under the menu bar.
- An X client that asks to leave maximized reads the state it is in
  afterwards. Firefox, told it was still maximized, asked to leave again at
  every other double click on its titlebar.
- An X window's gravity says whether the position its client chose is its
  frame's or its content's. Qt's dialogs opened a titlebar too low.
- An X menu closes on a press the X server never sees, over the desktop or a
  Wayland window.
- When the key window closes, the next one takes the keyboard.
- An input method has a virtual keyboard to hand keys on with. Without one
  every key it has no use for is lost.
- Accents are composed for a client whose text field is enabled. GTK 4 on
  Wayland drops accent keys and leaves them to the compositor.
- A client hears of the layout in use, whether a key holds it or switched to
  it. A switch reached none.
- A pen's every event says where it is, also when it moves along one axis or
  only presses harder. One that did not looked like the pen leaving.
- A client learns of a pen that comes near over the desktop, before it moves
  over the client's window.
- Someone answers `org.freedesktop.ScreenSaver` on the session bus. Firefox,
  and Chrome as an X client, ask nowhere else that Nucleus hears, so the
  session locked in the middle of a video.
- No desktop shortcut takes a plain key. One bound to Escape kept it from
  every application.
- A pointer lock asked for with the pointer already in the window begins at
  once, and ends when another window takes the keyboard.
- A surface that confines the pointer keeps it over its window's resize edges.
- A surface takes a shell role after a commit that carried no buffer.
- A client's declared pool size is bounded far above what it maps.

## Build reuse

The [cutover comparison](../../architecture/system-architecture-qualification.md#historical-attribution)
accounts for predicted and observed rebuilds, including the failed Wayland
benchmark and workloads missing from the hosted run.

## Open evidence

| Observation | Closes when |
| --- | --- |
| Suspend and resume with clients running | `SeatTests` switches the virtual terminal away and back with a key window. Run the seat tier with the matrix's clients on a physical display. |
| A game through Proton or gamescope | One is chosen. SDL's own Vulkan program stands for native games. |
| Display-wide limits other than connections engaging in a session | A workload reaches one. The fixtures reach each with reduced budgets. |
| Layer-shell acknowledgements withheld across unmap, destruction and disconnect, and fragmented or nested commits beside a presenting client | A defect reproduces there. The runtime suite covers serial wrap, layer remap and 256 fragments a region with one client. |
| Wait reasons for acquire, storage and CPU service in desktop measurements | [Presentation qualification](../compositor/compositor-hardware-qualification.md#presentation-failure-cases) attributes a missed frame to one of them. |

DRM, device loss and physical display behavior belong to the
[residual compositor qualification](wayland-compositor-residual-qualification-plan.md)
and its [hardware procedure](../compositor/compositor-hardware-qualification.md).
