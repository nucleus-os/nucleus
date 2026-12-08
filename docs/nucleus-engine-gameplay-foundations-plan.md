# Nucleus engine gameplay foundations plan

Status: active.

## Invariant

`NucleusEngine` provides the systems every game built on it needs between the
world runtime and its gameplay: skeletal animation, navigation and crowds,
combat queries, visual effects, environment rendering, spatial audio, and
seeded stage generation. Each
is an engine module with a Swift API, TypeScript bindings generated from its
[Nitro](nitro-plan.md) specs, and declarative data authored in TypeScript, and each exposes
its state through the command surface, captures, and inspection like every
other engine system.

The simulation and the presentation are separate, and the line between them is
fixed:

- **The simulation** is deterministic and authoritative. It reads animation
  only as authored data (clip durations, event timelines, gameplay volumes),
  never as sampled poses. Navigation queries and combat queries run in the
  simulation against baked navigation meshes and Jolt collision. A zone server
  runs the simulation headless with no presentation module loaded.
- **The presentation** samples and blends poses, skins meshes, simulates
  effects, renders environments, and plays audio from simulation state and
  simulation events. Nothing it computes reaches simulation state, so it varies
  freely between devices, quality tiers, and frame rates.

Solved problems use established libraries behind `noexcept` C++ entry points,
as root-managed submodules: ozz-animation for skeletal animation, and Recast
and Detour for navigation mesh baking, queries, and crowds. Engine code owns
the integration, the data formats, and everything the rendering differentiates.

These modules build on the world runtime, renderer, physics, and mixer of the
[engine core plan](nucleus-engine-core-plan.md), the gameplay runtime of the
[engine scripting plan](nucleus-engine-scripting-plan.md), and the compute
passes of the [typed shaders plan](nucleus-engine-typed-shaders-plan.md).

## Phase 1 — Skeletal animation runtime

The asset pipeline imports glTF skins and animations into cooked skeletons and
compressed ozz clips. The presentation samples clips, blends them, and writes
skinning matrices; the renderer skins meshes in a compute pass into per-frame
vertex buffers that the visibility buffer draws like static geometry, with
cluster bounds refit from the skinned positions. Characters beyond a screen-size
threshold update at reduced rates and the farthest draw as impostors.

Gate: a skinned character matches its Blender reference within the parity
thresholds; the Archive district renders 1,000 animated characters at 60 fps on
the development machine with their animation cost measured through Tracy.

## Phase 2 — Animation control

TypeScript declares state machines, blend spaces, and layered blends
(locomotion, upper-body actions, additive reactions) as data the presentation
evaluates. Clips carry event timelines (footsteps, hit windows, effect and
sound cues) that the simulation reads by clip time, so an action's timing is
the same on the server and every client. The simulation owns character
position; the presentation follows it, with two-bone foot IK against the
ground and look-at aiming.

A first-person camera renders the player's arms and held tools as a view model:
a separate pass with its own field of view and near plane, depth-tested against
itself and composited over the world, lit by the world's lights and probes, and
casting no shadow into the scene. A tool's readout (charge, mode, warnings) is a
React Native surface rendered into a texture on the tool's mesh.

A piloted machine is the same model at a larger scale. Its cockpit renders as an
interior view model around the camera, its instruments are React Native
surfaces on the cockpit's meshes, and its canopy takes the same rain and
condensation as a helmet visor. A walking machine's legs place their feet with
IK against the ground, and its gait follows the simulation's body, which Jolt
moves; the presentation never moves the body. A driven vehicle is a Jolt
wheeled or tracked vehicle constraint stepped in the simulation, with
suspension, traction that depends on the ground's material, and damage as
simulation state; its cab is the same interior view model with React Native
instruments and a wet windscreen. A buoyant aircraft is a Jolt body with lift,
drag, thrust, and trim forces computed in the simulation from the wind field,
with lift tied to envelope state, so damage that costs lift is simulation
state; its docking reads closing speed and alignment from the simulation.

Gate: a character walks, runs, turns, and climbs slopes with grounded feet; a
recorded input stream produces identical event ticks on macOS arm64 and Linux
x86_64; a first-person view model never clips into walls at
any field of view, and its readout updates with the tool's state; a walking
machine crosses broken ground with planted feet while its cockpit instruments
track its simulated state; a driven vehicle's recorded drive over loose and
rocky ground replays to identical per-tick state on each platform; a recorded
flight through gusts and shear to a docking replays the same way.

## Phase 3 — Navigation and crowds

The bake runs Recast over each zone's collision to produce tiled navigation
meshes with area costs and off-mesh links. The simulation queries paths and
steers agents with Detour's crowd, with avoidance and per-agent speeds, and
gameplay drives agents through TypeScript. Captures render navigation meshes
and agent paths as an overlay, and `nucleus inspect` reports an agent's path,
target, and steering state.

Gate: 500 agents cross the Archive district to scattered goals without
interpenetrating static geometry or each other; a headless run reproduces their
paths exactly on one architecture; the server is the authority for all
non-player agents, so cross-architecture identity is not required.

## Phase 4 — Combat queries and abilities

Characters carry authored gameplay volumes. The simulation provides ray, shape,
and sweep queries against them and Jolt collision, projectiles with travel
time, and ability timelines declared in TypeScript (cast, wind-up, hit window,
recovery, cooldown) driven by the clip event timelines of Phase 2. Damage and
status effects are components that gameplay owns. Every hit records its query
and result in the world journal, so `nucleus why` explains it.

Gate: a squad of four against two walking machines plays through a headless
scenario to identical outcomes on all three platforms, and every damage event
in it is explained by the journal.

## Phase 5 — Visual effects

An effect is declared in TypeScript as emitters (GPU particles simulated in a
typed compute pass, ribbons and trails, mesh particles, flipbooks, decals, and
light pulses) with spawn rules, lifetimes, and per-effect budgets. Simulation
events and clip cues trigger effects; effects never write simulation state.
Particles light and sort with the renderer's transparency, collide against the
depth buffer, and scale by quality tier. Captures report each effect's particle
count and GPU time.

Gate: a dead-industrial scene with rain, sparks, smoke, muzzle flashes, and
impact decals stays within its declared effect budget at 60 fps on the
development machine and on a base M-series laptop at the laptop tier.

## Phase 6 — Environment and material rendering

The renderer gains planar and screen-space water with flow maps for rivers and
waterfalls, froxel volumetric fog lit by the scene's lights, a physically based
sky and atmosphere with time of day, volumetric clouds the camera flies through
and above and below, lightning that lights the clouds and the scene, rain and
condensation on a helmet visor, heat haze, and wind-driven foliage animation,
each as frame-graph passes with quality tiers.

Translucent growth (crystal, amber membrane, glassy web) is one material model:
refraction through the scene behind it, thin-film iridescence, internal
emission from glowing nodes, and absorption by thickness, rendered in the
transparency pass with sorted layers. Breakable meshes carry
pre-fractured pieces cooked by the asset pipeline; the simulation decides that
a piece breaks, and the presentation swaps in its fragments with physics and
particles. Growth is a material parameter the simulation drives, so crystal
spreads over a mesh without new geometry.

Wind is a field the simulation owns: speed and direction by altitude band, with
gusts, shear, and fronts that move, so it drives aircraft and particles alike,
and clouds and weather render from the same field.

Large outdoor regions are heightfield terrain streamed by tile around the
camera, with hand-built sites placed into generated ground, LOD that holds at
driving speed, and dust storms as volumetric weather that cuts visibility. A
vehicle throws dust from its wheels, and its tracks stay in the ground as
decals the world state keeps.

Every object can carry a temperature the simulation owns. A thermal view is a
post effect that renders those temperatures, blended over the ambient
temperature, through a palette with a scale, so a scanner sees what is hotter
than its surroundings without any second scene.

Gate: a biosphere scene with a waterfall, a lit river, volumetric fog, swaying
foliage, and a night sky matches its look-development reference within the
parity thresholds, at 60 fps on the development machine; a station deck in
cloud and lightning, seen through a rain-streaked visor, with amber membranes
grown over it, matches its look-development reference, and a frozen membrane
shatters into its cooked fragments and regrows through its growth parameter;
the same scene's thermal view shows a creature hotter than the ground around it,
with the temperatures the simulation set; a vehicle driven at 60 km/h across a
four-square-kilometre canyon region never waits on a terrain tile, and its
tracks are still there when the player returns.

## Phase 7 — Spatial audio and dialogue

The mixer of engine core Phase 7 gains 3D sources with distance attenuation,
HRTF spatialization for headphones, occlusion and obstruction from Jolt
queries, reverb zones authored in scenes, buses with ducking, and streamed
music and ambience. Clip cues and simulation events trigger sounds. Dialogue
lines are voice assets with subtitle text and timing, played through a dialogue
channel that UI subscribes to.

Gate: in the Archive district, footsteps, crowd ambience, and a fountain
spatialize and occlude correctly as the listener moves, verified by mixer tests
and by the user on hardware, and a dialogue line plays with its subtitles in
the React Native UI.

## Phase 8 — Seeded stage generation

A stage generator assembles playable spaces from authored modules under a seed.
Modules are scenes with connection sockets (doorways, bridges, tunnel ends,
terrain edges) and tags; generation rules are authored in TypeScript as a
layout grammar with constraints on size, branching, pacing, and placement of
contents, creatures, and weather. Generation runs in the simulation from the
world's seeded random streams, so a seed builds the same stage on every
platform, and the result is an ordinary scene that bakes its navigation mesh and
streams like any other.

Every generated stage is checked headless: the navigation mesh connects the
entrance to every exit, placement rules and budgets hold, and scenarios a
project supplies (for example, that a stage can be crossed with a given amount
of a resource) pass. `nucleus generate sweep` runs the checks over a range of
seeds, and a failing seed is a reproducible test case that builds the same
stage and replays the same scenario. A run's state (seed, generated world, what
a player carries) is kept apart from a project's persistent state, so a run can
end and the persistent state carries on. A run can be suspended: the world
snapshot, its random streams, and the run state are written to one file, and
resuming restores them and continues the simulation exactly where it stopped.
A project decides whether resuming consumes the file, so a hardcore game can
suspend without allowing a death to be undone.

Gate: a sweep over a thousand seeds of a sample module set produces stages that
all pass their checks, a deliberately broken module set produces failing seeds
that reproduce identically on every platform, and the same seed builds a
byte-identical scene on macOS arm64 and Linux x86_64; a run
suspended mid-stage and resumed reaches the same per-tick world-state hashes as
the same run played without suspending.

## Phase 9 — Prove the foundations in one playable run

A generated run becomes a playable slice built only on engine modules and
TypeScript gameplay: a first-person character with a view model, a piloted
aircraft flown through wind to dock at a generated station, a creature with
perception, one encounter, a conversation in React Native UI, and an end to the
run that keeps persistent state, all exercised by headless scenarios.

Gate: a person plays the slice from start to finish on several seeds without a
crash, and its scenarios pass on all three platforms.
