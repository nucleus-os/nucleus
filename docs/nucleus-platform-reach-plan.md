# Nucleus platform reach plan

Status: active. Phase 1 lands with Phase 3 of the
[engine core plan](nucleus-engine-core-plan.md) and Phase 2 with its Phase 4.
Phase 3 follows the
[Windows Vulkan app host plan](windows-vulkan-app-host-plan.md) and Phase 8
of the
[engine projects and editor plan](nucleus-engine-projects-and-editor-plan.md).
Phase 5 follows the [Android render stack plan](android-render-stack-plan.md)
and the [Android Swift/Java qualification](android-swift-java-qualification.md).
Phases 7 through 9, the consoles, are deferred until a game built on the engine
is viable: Homo Infinitus playable as an engine project under Phase 10 of the
projects and editor plan, with a build that can serve as each console maker's
concept pitch.

## Invariant

Nucleus applications and engine games build for every target below from one
source tree. Each target states its hard requirements, and a device that lacks
one fails clearly at startup.

| Target | Architecture | Requirements | Editor and tool | Game renderer tier |
|---|---|---|---|---|
| macOS | arm64 | macOS 27, Apple M1 or later (Metal 4) | yes | desktop |
| Linux | x86_64, then arm64 | the Ubuntu 26.04 baseline, Vulkan 1.4 | yes | desktop |
| Windows | x86_64, then arm64 | Windows 11, Vulkan 1.4 | yes | desktop |
| iOS and iPadOS | arm64 | iOS 27, A14 or later (Metal 4) | no | mobile |
| Android | arm64 | the mobile tier's Vulkan profile | no | mobile |
| Xbox Series X\|S | x86_64 | the Microsoft GDK, Direct3D 12 | no | desktop |
| PlayStation 5 | x86_64 | Sony's SDK and graphics API | no | desktop |
| Nintendo Switch 2 | arm64 | Nintendo's SDK, NVN2 | no | mobile |

The renderer has two designed tiers. Neither is a fallback for the other.

- The **desktop tier** is the renderer of the engine core plan: mesh and object
  shaders, bindless resources, and its full pass set.
- The **mobile tier** is built for tile-based and bandwidth-limited GPUs:
  - each frame stays inside as few render passes as it can, on transient
    attachments that never leave tile memory (memoryless on Metal, lazily
    allocated on Vulkan);
  - geometry runs through the vertex pipeline with no mesh or object
    shaders;
  - textures are ASTC;
  - post-processing fits a per-frame bandwidth budget.

An export target fixes its tier at build time, and nothing detects it at
runtime. Any desktop runs either tier, so mobile rendering is developed and
tested on a Mac or a Linux machine.

Assets cook per target. The target is part of every cooked asset's identity,
and an export contains only its target's cooked assets:

- BC7 textures for desktop-tier targets and ASTC for mobile-tier targets;
- shader binaries for the target's backend;
- audio in a codec `react-native-audio-api` decodes on the target.

Platform work, such as hosts, toolchains, and the GPU layer's public backends,
lands in this repository. Engine work, such as tiers, cooking, export
targets, and platform services, lands in the engine repository of the
[engine product boundary plan](nucleus-engine-product-boundary-plan.md).

Console code is under the console makers' NDAs, so it forms a fourth tier
beside the boundary plan's three. It lives in private repositories, one per
console. It reaches only licensees whom that console's maker has approved as
developers. It builds on self-hosted machines with dev kits, never on
GitHub-hosted runners.

## Decisions

- **Tiers per export target, not per device.** A tier picked at runtime would
  ship both tiers in every game and test neither as shipped. Apple's A14 and
  M1 share a GPU family, so mesh shading is available on every Apple target.
  iPhone still takes the mobile tier, because its limits are bandwidth and
  heat, not features.
- **The mobile tier's Vulkan requirements follow the installed base.** In
  early 2026, the Android 2025 Vulkan profile covered about 81.5% of active
  Vulkan devices, and the Android 16 profile under 1%. The desktop tier's
  Vulkan 1.4 requirements would exclude almost every phone, so Phase 2 names
  a profile that the large majority of active devices meet.
- **Vulkan on Windows; Direct3D 12 for Xbox only.** Windows keeps the Vulkan
  backend, as the Windows plan decides. Xbox offers no Vulkan, so its backend
  is Direct3D 12. Phase 8 develops that backend first against Windows' public
  Direct3D 12, in tests that never ship.
- **UI on consoles draws through the GPU layer.** Skia Graphite has Metal,
  Vulkan, and Dawn backends, and none runs on a console. A Graphite backend
  written over the GPU layer's `GPUDevice` draws NucleusUI and React Native
  wherever the GPU layer runs. Each console then needs only its GPU backend.
- **Consoles wait for a viable game.**
  - Every console maker grants SDK access and dev kits for an approved game
    concept, and Homo Infinitus is that concept.
  - Swift has no public precedent on Xbox or PlayStation. On Switch it has
    only hobbyist toolchains.
  - Console work starts when a playable game can make the pitch and pay back
    the ports.

## Phase 1 — Cook per target

This phase lands with Phase 3 of the engine core plan.

- The cook takes an export target, which becomes part of each cooked asset's
  identity.
- Textures encode to BC7 for desktop-tier targets and to ASTC for mobile-tier
  targets. The ASTC encoder is Arm's `astc-encoder`, which compiles in the
  engine repository like the engine's other third-party sources.
- Shaders compile per target backend.
- `nucleus export` packs only its target's cooked assets.

Gate:

- One project cooks for `macos-arm64` and for a mobile target; the first
  holds only BC7 textures and the second only ASTC.
- Recooking for one target leaves the other target's cooked assets
  untouched.

## Phase 2 — Build the renderer's tiers

This phase lands with Phase 4 of the engine core plan.

- Every pass the renderer port brings over declares its tiers.
- Each tier states its hard requirements: the desktop tier those of the
  engine core plan, and the mobile tier the Vulkan profile and Metal family
  it names.
- A project's registered render pipelines declare the tiers they support, and
  export refuses a target whose tier a pipeline lacks.
- `nucleus run --tier mobile` runs the mobile tier on a desktop.
- Metal's and Vulkan's GPU counters measure each frame's memory traffic
  against the mobile tier's budget.

Gate:

- The renderer's golden scenes match their references in each tier on macOS
  and on the Linux GPU lane.
- On macOS, the mobile tier stays within its bandwidth budget on every golden
  scene and allocates no attachment it could keep transient.

## Phase 3 — Ship on Windows

This phase follows the Windows Vulkan app host plan, which brings NucleusUI,
React Native, and MSIX packaging to Windows x86_64.

**Engine.** The engine runs on Windows on the Vulkan backend, with the editor
viewport's shared texture and fence crossing processes as Win32 handles.

**Audio.** `react-native-audio-api` gains a Nucleus backend over WASAPI for
output and capture.

**Input.** The Windows host reports controllers through GameInput, the input
API Windows shares with the Xbox GDK, in the standard layout of the
[game input plan](nucleus-game-input-plan.md), and locks the pointer with
`ClipCursor` and raw input's relative motion.

**Tools.** The `nucleus` tool and the editor run on Windows:

- `NucleusPTY` drives ConPTY, so terminals work;
- the code editor runs the language servers and debug adapter of the
  swift.org Windows toolchain: sourcekit-lsp, clangd, and lldb-dap;
- the desktop foundations' single-instance launch reaches the running editor
  through a per-session named pipe.

**Export.** `nucleus export --target windows-x86_64` produces an
Authenticode-signed application directory, the layout stores such as Steam
take, and an MSIX package.

Gate:

- On a clean Windows 11 machine, the published tool and editor create, edit,
  run, and export the template project.
- The terminal and code editor gates pass on Windows.
- The exported game runs on a clean Windows 11 install with no developer
  tools.
- The user qualifies the editor and the game on the dual-boot installation.

## Phase 4 — Ship on iOS and iPadOS

**Host.** A UIKit host gives NucleusUI:

- a `UIWindowScene` per window;
- touch and Apple Pencil input;
- text input through `UITextInput`;
- safe areas and keyboard avoidance;
- the application lifecycle, with rendering and frame loops suspended in the
  background;
- memory-pressure handling;
- accessibility through the `AccessibilityTree` adapter for UIKit.

This is Phase 2 of the [application runtime roadmap](app-runtime-roadmap.md)
for iOS.

**SDK.** The SDK's XCFramework gains `ios-arm64` and `ios-arm64-simulator`
slices, and its products build for iOS. React Native runs on the Nucleus
React host, whose Hermes bytecode already satisfies iOS's no-JIT rule.

**Engine.** The engine runs the mobile tier on the shared Metal backend.
Audio uses `react-native-audio-api`'s upstream iOS backend and its audio
session, and controllers come through GameController as on macOS.

**Export.** `nucleus export --target ios-arm64` produces a signed archive for
TestFlight and the App Store, for iPhone and iPad alike.

Gate:

- The reference app and the template game run on an iPhone 12, the A14
  floor, and on an iPad.
- The mobile tier holds 60 frames per second on the golden scenes on the
  iPhone 12.
- An exported build uploads to TestFlight and passes App Store processing.

## Phase 5 — Ship on Android

This phase follows the Android render stack plan and the Android Swift/Java
qualification, which complete NucleusUI and React Native on Android.

**Engine.** The engine runs the mobile tier on the Vulkan backend, with:

- audio through `react-native-audio-api`'s upstream Android backend;
- touch, and controllers through `GameActivity` in the game input plan's
  standard layout;
- surface loss and recreation across the activity lifecycle.

**Export.** `nucleus export --target android-arm64` produces a signed Android
App Bundle for Google Play and an APK for side-loading.

Gate:

- The template game runs on the reference Android device: a mid-range phone,
  chosen when this phase starts, that meets the mobile tier's profile.
- The mobile tier holds 60 frames per second on the golden scenes on that
  device.
- `bundletool` validates the exported bundle.

## Phase 6 — Add arm64 desktops

Windows arm64 and Linux arm64 become build roles. This replaces the exclusions
in the Windows plan and in Collider's architecture: each role builds natively
on GitHub-hosted arm64 runners, as its x86_64 counterpart does. On both, the
tool, the editor, and desktop-tier exports require the same Vulkan features as
on x86_64.

Gate: the Windows and Linux gates of this plan and of the projects and editor
plan pass on arm64 hardware.

## Phase 7 — Obtain console access

Status: deferred until a game built on the engine is viable.

Noesis Reality LLC applies to each console maker as a game developer, with
Homo Infinitus as its concept.

- **Xbox.**
  1. Enroll in Partner Center. The public side of the GDK is usable from
     enrollment.
  2. From the Partner Dashboard, apply to ID@Xbox: sign the Title License
     Agreement and the GDK License Agreement, and submit the concept.
  3. After the concept is approved, Microsoft onboards the studio for dev kit
     hardware.

  Microsoft charges no fee to apply, certify, or publish.
- **PlayStation.**
  1. Register on PlayStation Partners as a legal entity.
  2. Sign the partner agreement, which opens the SDK, tools, and
     documentation.
  3. After the concept is accepted, request a development kit and a test kit
     through the Development Hardware Loan program, which lends them free for
     two years.
- **Nintendo.**
  1. Register on the Nintendo Developer Portal and accept its NDA.
  2. Submit the Nintendo Switch access request.

  Approval for Switch 2 weighs what the game brings to the platform, so
  Nintendo is approached last, with the strongest build.

Onboarding with each maker settles two questions before any port starts:

- whether its agreements and certification accept a game built with the
  engine's own Swift toolchain;
- what its tools and middleware program lets the engine distribute to
  licensees.

Counsel reviews every agreement before it is signed.

The NDA tier is set up for each console the studio is approved for:

- a private repository;
- self-hosted CI machines with that console's dev kits;
- console approval recorded by the account service, which the engine registry
  checks before serving that console's modules. Nintendo's portal provides
  this check through its middleware authorization.

Gate: for each console pursued, the agreements are signed, the dev kits are
on site, and the maker's answer on the Swift toolchain is recorded.

## Phase 8 — Prove each console

Status: deferred until a game built on the engine is viable.

Consoles are proven one at a time, Xbox first, then Switch 2, then
PlayStation 5. A console that fails its gate stops there. Each proof brings
up four things:

- **Swift.** The Swift runtime, standard library, concurrency, and the
  Foundation the engine uses, ported to the console's OS and built with its
  SDK's toolchain. On Xbox that is the GDK's subset of the Windows API, built
  from the swift.org Windows toolchain's MSVC pairing.
- **The GPU backend.** A `GPUDevice` conformance per console API:
  - Direct3D 12 on Xbox, from Slang's DXIL output;
  - NVN2 on Switch 2;
  - Sony's API on PlayStation 5.

  Shaders reach each console's format through Slang or the SDK's own
  compiler.
- **UI.** The Skia Graphite backend over `GPUDevice`, with Graphite's
  generated shaders compiled into the console's format.
- **Native dependencies.** Hermes, React Native's C++ core with folly, Jolt,
  and the engine's other native libraries, built with the console's toolchain.

Gate: on each console's dev kit, the template game renders its scene in its
tier with a React Native heads-up display drawn through Graphite, and passes
its capture tests.

## Phase 9 — Ship on consoles

Status: deferred until a game built on the engine is viable.

**Platform services.** A platform-services layer gives games one API for:

- saves;
- users and accounts;
- achievements and trophies;
- entitlements;
- suspend and resume;
- controller loss.

Each proven console implements it to its maker's certification requirements.

**Export.** `nucleus export` gains each proven console's target, packaged with
that console's SDK tools.

**Licensees.** Each studio that ships an engine game on a console holds its
own access from that console's maker:

- its own approved developer account, agreements, and accepted game concept;
- the console's SDK, installed from the maker's portal under its own license;
- dev kits;
- its own certification submission, or its publisher's.

The engine never redistributes any part of a console SDK, and its console
modules build against the licensee's installed SDK. Under each maker's
middleware agreement, the modules reach licensees through the engine registry
only after the account service confirms the licensee's approval for that
console. A studio without console access ships through a publisher or porting
studio that holds it, and that partner passes the same check.

Gate: Homo Infinitus passes certification on each proven console, and a
licensee approved for a console builds and runs the template game on its dev
kit from the delivered modules.
