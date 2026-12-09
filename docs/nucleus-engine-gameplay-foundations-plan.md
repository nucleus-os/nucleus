# Nucleus engine gameplay foundations plan

Status: active.

## Invariant

`NucleusEngine` provides the systems every game built on it needs beyond the
scene, renderer, and physics: skeletal animation, navigation and crowds,
combat queries, visual effects, environment rendering, and seeded stage
generation. Each is an engine module with a Swift API and
Nitro objects of the [engine scripting plan](nucleus-engine-scripting-plan.md),
React components where it places things in a scene, and declarative data
authored in TypeScript as plain values passed to those objects. Each runs as
native systems in the engine's frame loop, so a game that only configures it
runs no JavaScript per frame, and each reports its state through its objects
and through captures.

The modules hold no game rules. Damage, status, ownership of a run, and
anything a game saves are the game's own state, kept wherever the game keeps
it; the modules report what happened (a clip event, a hit, a contact, an
agent's arrival) to frame listeners and native code, and take what to do next
through their objects.

Solved problems use established libraries behind `noexcept` C++ entry points,
as root-managed submodules: ozz-animation for skeletal animation, and Recast
and Detour for navigation mesh baking, queries, and crowds. Engine code owns
the integration, the data formats, and everything the rendering differentiates.

Audio is not an engine module. Games build their soundscapes from
`react-native-audio-api`'s Web Audio nodes, and Phase 7 adds what those nodes
lack for a 3D game.

These modules build on the scene, renderer, and physics of the
[engine core plan](nucleus-engine-core-plan.md), the objects of the scripting
plan, and the compute passes of the
[typed shaders plan](nucleus-engine-typed-shaders-plan.md).

## Phase 1 — Skeletal animation runtime

The asset pipeline imports glTF skins and animations into cooked skeletons and
compressed ozz clips. The engine samples clips, blends them, and writes
skinning matrices; the renderer skins meshes in a compute pass into per-frame
vertex buffers that the visibility buffer draws like static geometry, with
cluster bounds refit from the skinned positions. Characters beyond a screen-size
threshold update at reduced rates and the farthest draw as impostors.

Gate: a skinned character matches its Blender reference within the parity
thresholds; the Archive district renders 1,000 animated characters at 60 fps on
the development machine with their animation cost measured through Tracy.

## Phase 2 — Animation control

TypeScript declares state machines, blend spaces, and layered blends
(locomotion, upper-body actions, additive reactions) as data the engine
evaluates each frame. Clips carry event timelines (footsteps, hit windows,
effect and sound cues), which the engine reports by clip time, so an action's
timing does not depend on the frame rate. A character's position follows its
Jolt character controller, and its pose follows the position, with two-bone
foot IK against the ground and look-at aiming.

A first-person camera renders the player's arms and held tools as a view model:
a separate pass with its own field of view and near plane, depth-tested against
itself and composited over the world, lit by the world's lights and probes, and
casting no shadow into the scene. A tool's readout (charge, mode, warnings) is a
React Native surface rendered into a texture on the tool's mesh.

A piloted machine is the same model at a larger scale. Its cockpit renders as an
interior view model around the camera, its instruments are React Native
surfaces on the cockpit's meshes, and its canopy takes the same rain and
condensation as a helmet visor. A walking machine's legs place their feet with
IK against the ground, and its gait follows its Jolt body; animation never
moves the body. A driven vehicle is a Jolt wheeled or tracked vehicle
constraint, with suspension and traction that depends on the ground's
material; its cab is the same interior view model with React Native
instruments and a wet windscreen. A buoyant aircraft is a Jolt body with lift,
drag, thrust, and trim forces computed at each physics step from the wind
field, with lift tied to an envelope parameter the game sets, so damage that
costs lift is a parameter change; its docking reads closing speed and
alignment from the two bodies.

Gate: a character walks, runs, turns, and climbs slopes with grounded feet;
clip events arrive at their authored clip times at 30, 60, and 120 frames per
second; a first-person view model never clips into walls at any field of view,
and its readout updates with the tool's state; a walking machine crosses
broken ground with planted feet while its cockpit instruments track its
state; a driven vehicle crosses loose and rocky ground with traction that
changes with the ground's material; a flight through gusts and shear ends in a
docking.

## Phase 3 — Navigation and crowds

The bake runs Recast over each zone's collision to produce tiled navigation
meshes with area costs and off-mesh links. The engine queries paths and steers
agents with Detour's crowd in its frame loop, with avoidance and per-agent
speeds, and games set agents' goals through a crowd object, which reports each
agent's path, target, and steering state. Captures render navigation meshes
and agent paths as an overlay.

Gate: 500 agents cross the Archive district to scattered goals without
interpenetrating static geometry or each other, with the crowd's update within
its frame budget, measured through Tracy.

## Phase 4 — Combat queries and abilities

Characters carry authored gameplay volumes. The engine provides ray, shape,
and sweep queries against them and Jolt collision, projectiles with travel
time, and ability timelines declared in TypeScript (cast, wind-up, hit window,
recovery, cooldown) driven by the clip event timelines of Phase 2. A hit is
reported with its query, the volume it struck, and the point and normal; what
it does is the game's.

Gate: a squad of four against two walking machines fights through a headless
run in which every hit lands inside its ability's hit window and reports the
volume it struck, and projectiles in flight cost no JavaScript per frame.

## Phase 5 — Visual effects

An effect is declared in TypeScript as emitters (GPU particles simulated in a
typed compute pass, ribbons and trails, mesh particles, flipbooks, decals, and
light pulses) with spawn rules, lifetimes, and per-effect budgets. Game code
and clip cues trigger effects through effect objects.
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
pre-fractured pieces cooked by the asset pipeline; the game decides that a
piece breaks, and the engine swaps in its fragments with physics and
particles. Growth is a material parameter the game drives, so crystal spreads
over a mesh without new geometry.

Wind is an engine field: speed and direction by altitude band, with gusts,
shear, and fronts that move. Physics forces, particles, clouds, and weather
all read the same field.

Large outdoor regions are heightfield terrain streamed by tile around the
camera, with hand-built sites placed into generated ground, LOD that holds at
driving speed, and dust storms as volumetric weather that cuts visibility. A
vehicle throws dust from its wheels, and its tracks stay in the ground as
decals the terrain keeps.

Every object can carry a temperature the game sets. A thermal view is a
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
with the temperatures the game set; a vehicle driven at 60 km/h across a
four-square-kilometre canyon region never waits on a terrain tile, and its
tracks are still there when the player returns.

## Phase 7 — Spatial audio on Web Audio

`react-native-audio-api`'s panner implements only the equal-power panning
model, so headphone listeners cannot place a sound above, below, or behind
them.

- **HRTF.** The library's `PannerNode` gains the HRTF panning model the Web
  Audio specification defines, convolving each source with head-related
  impulse responses interpolated by direction. The change is offered
  upstream and carried meanwhile as a `nucleus-os` fork of the library at the
  version the SDK pins.
- **Positions from the engine.** A game reads its listener's and sources'
  transforms from the engine and sets the panners' positions and
  orientations with the library's parameter ramps, so moving sources glide
  between JavaScript frames instead of stepping.
- **Built from nodes.** Distance attenuation, occlusion from Jolt ray queries
  driving a low-pass filter, reverb zones as convolvers crossfaded by
  position, buses with ducking, and streamed music and ambience are the
  game's own graph; the template project shows each.

Gate: in the Archive district, footsteps, crowd ambience, and a fountain
spatialize through HRTF and occlude as the listener moves, verified by
`OfflineAudioContext` renders against reference responses and by the user on
headphones; a source moving at running speed past the listener pans without
audible steps.

## Phase 8 — Seeded stage generation

A stage generator assembles playable spaces from authored modules under a seed.
Modules are models with connection sockets (doorways, bridges, tunnel ends,
terrain edges) and tags; generation rules are authored in TypeScript as a
layout grammar with constraints on size, branching, pacing, and placement of
contents, creatures, and weather. The generator is pure TypeScript over its own
seeded integer random generator, so a seed builds the same layout on every
platform. A layout is a plain value that React components render, and its
navigation mesh bakes from its modules' cooked collision when it loads.

`nucleus generate sweep` runs a generator headless over a range of seeds and
checks each stage: the navigation mesh connects the entrance to every exit,
placement rules and budgets hold, and checks the project supplies as
TypeScript functions (for example, that a stage can be crossed with a given
amount of a resource) pass. A failing seed is a reproducible test case that
builds the same layout. What a run keeps (its seed, what a player carries) and
what persists between runs are the game's own state, so suspending a run saves
what the game keeps, and resuming rebuilds the stage from its seed.

Gate: a sweep over a thousand seeds of a sample module set produces stages that
all pass their checks; a deliberately broken module set produces failing seeds
that reproduce identically on every platform; the same seed builds an
identical layout on macOS arm64 and Linux x86_64; a run suspended mid-stage
and resumed rebuilds the same stage with the player's carried state.

## Phase 9 — Prove the foundations in one playable run

A generated run becomes a playable slice built only on engine modules and a
React Native application: a first-person character with a view model, a
piloted aircraft flown through wind to dock at a generated station, a creature
with perception, one encounter, a conversation in React Native UI, and an end
to the run that keeps persistent state.

Gate: a person plays the slice from start to finish on several seeds without a
crash on macOS and on Linux, and its capture tests pass on both.
