# Nucleus engine product boundary plan

Status: active. Phases 1 and 2 have no prerequisite. Phase 3 precedes Phase 3
of the [engine core plan](nucleus-engine-core-plan.md) and Phase 1 of the
[Nucleus code editor plan](nucleus-code-editor-plan.md), so no proprietary
code lands in this repository. Phase 4 lands with Phase 1 of the
[engine projects and editor plan](nucleus-engine-projects-and-editor-plan.md).

## Invariant

Nucleus is an open platform, and the Nucleus engine is a proprietary product
built on it. Anything an application of any kind can use is open; anything
that exists only to make games with the engine is proprietary. Within the
product, anything a project or addon compiles against is source-available to
licensees, and anything that only runs as a tool is closed.

| Tier | License | Developed in | Delivered as |
|---|---|---|---|
| Open | Apache-2.0 | `nucleus-os/nucleus`, public | `nucleus-sdk`, the `@nucleus-os` npm packages, Linux packages, and this repository |
| Source-available | Nucleus Engine License | `nucleus-os/nucleus-engine`, private | the `nucleus.engine` Swift package and the `@nucleus-engine` npm packages, from the engine registry, readable with a licensee's token |
| Closed | Nucleus Engine License | `nucleus-os/nucleus-engine`, private | signed binaries |

The open tier is the platform:

- `Nucleus` (NucleusUI, the app model, and the desktop foundations),
  `NucleusDesktop`, `NucleusFoundation`, `NucleusSessionProtocol`, the render
  core with its Skia and text bridges, and the application hosts;
- the NitroUI platform: `NucleusNitroUI`, the `@nucleus-os` npm packages,
  and the Nitro, NitroUI, and Worklets forks, which keep their upstream
  licenses;
- `NucleusTerminal`, the terminal component;
- `NucleusGPU`, the GPU layer: its math, the `GPUDevice` API, the Metal and
  Vulkan backends, GPU profiling, and the Slang compiler with its build
  plugin;
- the Linux desktop: compositor, shell, session, and configuration;
- Collider;
- the platform's samples in `nucleus-os/samples` and the SDK's agent skill.

The source-available tier is the engine runtime and what projects compile
against:

- `NucleusEngine`: scene, assets, bake, the renderer and its shaders, the
  frame loop, physics, the engine's Nitro objects and views, typed
  shaders, gameplay foundations, the content-authoring libraries, and the
  developer tools that development builds carry;
- the `@nucleus-engine` npm packages: the engine's specs and TypeScript
  declarations, its React components, and the placement library;
- the project format, and the engine's samples and project templates.

The closed tier is the engine's tools:

- the tools that create, build, and export projects;
- the engine editor, including the code editor;
- the asset forge;
- the services that license and deliver the engine.

The tiers follow these rules:

- **Dependencies point toward the platform.** Open code depends on nothing
  proprietary and names no proprietary module, path, or product.
  Source-available code depends only on the platform, and closed code on both.
- **The engine is a platform consumer.** The engine repository reaches the
  platform only through its published packages, at the versions it pins, as
  any third party does. Every platform capability the engine uses is public,
  documented API designed for every application, and a platform change the
  engine needs lands here first. `package` access never crosses the boundary.
- **One open license.** First-party open code is Apache-2.0, with one license
  at this repository's root and in every package it publishes. Forks keep
  their upstream licenses: Nitro MIT, swift-java Apache-2.0. Revisions
  published before Phase 1 remain available under GPL-3.0.
- **No copyleft in what applications link.** Third-party code in any tier is
  under a permissive license (MIT, BSD, Apache-2.0, zlib, ISC, or similar). A
  copyleft library reaches an application only as a dynamically linked system
  library, such as glibc or libsystemd, never statically. The open compositor,
  which ships with its source, may carry LGPL protocol code that no
  application links.
- **Every distribution carries its notices.** The SDK release, the tool and
  editor, and every exported game carry the notices of the third-party code
  they contain, generated from the license inventory.
- **Documents live with their code.** The plans and architecture of the
  proprietary tiers live in the engine repository's `docs/`. This
  repository's documents describe only the platform.
- **Console code is a fourth tier.** Code written against a console maker's
  SDK is under that maker's NDA. It lives in private repositories and reaches
  only licensees the maker has approved, under the
  [platform reach plan](nucleus-platform-reach-plan.md).

The Nucleus Engine License is drafted with counsel. For the product to work
as designed, it lets a licensee:

- build and modify the engine for their own projects;
- ship exported games;
- publish addons, whose source contains no engine source, under licenses of
  their choosing;
- have the AI agents and model services they use read the engine source for
  their work;
- keep the terms of every version they received.

## Decisions

- **Two repositories, not a private monorepo with a public mirror.**
  - The platform is developed in the open. It keeps its contributor CI and
    free, attested GitHub-hosted runners, and needs no export filter that
    could leak proprietary code.
  - The cost is cross-repository change: a platform change lands and
    publishes before the engine moves its pin.
- **Source-available, not open-source, runtime.** Projects and addons compile
  the engine from source, its generic hot paths specialize in the project's
  build, and agents read it to work with it, so licensees need its source.
  Binary Swift modules are not an alternative: library evolution with C++
  interoperability and `package` access produces no usable interface.
- **The code editor is product.** It sets the editor apart, and nothing
  outside the editor uses it. It builds only on public platform API.
- **The GPU layer is platform.** It is general-purpose and already published,
  and the Cutaway sample's own renderer runs on it. The renderer built on it
  is proprietary.
- **The engine repository builds with SwiftPM and Bun, not Collider.**
  - The engine repository is a SwiftPM package that depends on `nucleus-sdk`
    exactly as a licensee's runtime package does, so its build is the build
    licensees run.
  - Its third-party native sources are submodules compiled as SwiftPM
    targets. Runtime targets declare only settings a remote package may
    declare, because licensees compile the same source.
  - Its CI runs on GitHub-hosted macOS and Ubuntu runners, billed by the
    minute because the repository is private. It fetches no product by
    identity, so it needs no artifact attestation.
- **The engine package depends on the SDK, not a copy of it.**
  - `nucleus.engine` declares `nucleus-sdk` by its URL at the exact version
    the engine was built against. SwiftPM resolves a registry package's
    source-control dependencies like any other versioned dependency, so a
    project or addon that also uses the platform directly shares that one
    SDK. A copy of the platform's sources inside the engine package would
    declare the same modules twice for such a project.
  - The SDK is published only by its URL, never to a registry, so it has one
    package identity in every graph. SwiftPM reports a conflict when one
    package arrives under both a registry identity and a URL.
- **A registry of our own on Cloudflare R2, not a hosted registry service.**
  - Hosted registries cap their access tokens per plan: Cloudsmith allows 100
    on Pro and 1,000 on Ultra. With one token per licensee, that caps
    licensees, and those services bill every gigabyte downloaded.
  - R2 bills storage and requests but nothing for data served, so delivery
    cost stays flat however many licensees download each release.
  - SwiftPM's registry protocol and npm's package protocol are a handful of
    read endpoints, and the account service that issues tokens is needed
    either way.
  - The engine's tools write each project's registry configuration, so
    licensees configure nothing.

## Phase 1 — Relicense the open tree

The root `LICENSE` becomes the Apache License 2.0, with a `NOTICE`, both naming
Noesis Reality LLC.

- `core/LICENSE-APACHE` and `core/LICENSE-MIT` are deleted.
- The root README's license line and the `license` field of every
  `@nucleus-os` package say `Apache-2.0`.
- `nucleus-os/samples` gains the same license.

The license inventory records every third-party library and vendored file in
the tree with its SPDX identifier and the notice it requires:

- the submodules, prebuilts, and the libraries merged into them;
- the vendored Vulkan headers;
- the Wayland protocol files and their generated code.

`tools/check-hygiene.sh` fails when a submodule, prebuilt, or vendored
third-party file is missing from the inventory. The SDK release carries
`LICENSE`, `NOTICE`, and a third-party notices file generated from the
inventory for every library its binary targets contain; Linux packages carry
the same for what they install.

Gate:

- A local SDK export carries the Apache license, the notice, and notices
  naming every library merged into `NucleusSkia`.
- Removing an inventory entry fails the hygiene check.
- GitHub reports Apache-2.0 for `nucleus-os/nucleus`.

## Phase 2 — Keep copyleft out of what applications link

Applications link the Linux window client statically. Its Wayland targets,
`WaylandProtocolsC`, `WaylandClientC`, and `WaylandClientDispatch`, carry the
KDE blur and app-menu protocols, whose protocol files and generated code are
LGPL-2.1-or-later. Only the compositor implements them. The protocol
generator emits them into compositor-only targets instead, and the client
targets carry only permissively licensed protocols.

The license inventory maps every target to the licenses of the code it
contains. A check fails when a target in the closure of an SDK product
contains code under a copyleft license.

Gate:

- The closures of the SDK's Linux products contain no LGPL or GPL code.
- The compositor's Wayland runtime tests pass, blur and app menus included,
  and so does the window client's conformance fixture.
- Adding a copyleft protocol to a client target fails the check.

## Phase 3 — Split the engine from the platform

**The engine repository.** `nucleus-os/nucleus-engine` is created private.

- Its root SwiftPM package depends on `nucleus-sdk` at an exact version.
- Its Bun workspace depends on the `@nucleus-os` packages at the same
  version.
- It has its own agent guide and `docs/`.
- It builds and tests with SwiftPM and Bun on GitHub-hosted macOS 27 and
  Ubuntu 26.04 runners.
- Work that needs an unpublished platform change builds against the local SDK
  export through a SwiftPM mirror, as the SDK plan's co-development decision
  describes. The engine commit that moves the pin fixes every caller.

**The GPU layer.** Apply the contract reviewed in [system architecture](nucleus-system-architecture-plan.md)
Phase 9. Record the product replacement in the API and ABI diagnostics
and migrate the consumer fixtures with the change. Keep shared device
and image contracts free of engine-specific shader defaults.

- The platform portion of `engine/` moves to `frameworks/gpu/`, and the `NucleusEngine` product becomes
  `NucleusGPU`.
- Its modules are renamed:
  - `EngineMath` becomes `GPUMath`;
  - `EngineGPU` becomes `GPUCore`;
  - `EngineGPUMetal` becomes `GPUMetal`;
  - `EngineProfile` becomes `GPUProfile`;
  - `EngineProfileSmoke` becomes `GPUProfileSmoke`.
- Its profiling switches become `GPU_PROFILE` and `GPU_PIPELINE_STATS`.
- `MetalDevice.ShaderSource.bundled` is deleted: a device's creator names its
  shader library.
- The engine core plan's Vulkan backend and its Slang compiler and plugin
  become a platform plan for `NucleusGPU`.
- The agent guide's repository map and list of supported external products
  replace `engine/` and `NucleusEngine` with `frameworks/gpu/` and `NucleusGPU`.

**Engine code.** `EngineShaders` and `EngineShaderTypes`, with their tests,
move to the engine repository as the first modules of its `NucleusEngine`,
which the renderer port builds on. Collider's SDK closure and export, the SDK
consumer fixture, the SDK's README and skill, and CI carry `NucleusGPU` in
place of `NucleusEngine`; the consumer fixture's `EngineConsumer` becomes a
`NucleusGPU` client that compiles its own shader library.

**Documents.** The proprietary plans move to the engine repository's `docs/`:

- the engine core plan without its GPU-layer phases;
- scripting, typed shaders, gameplay foundations, and content authoring;
- the asset forge, projects and editor, and the code editor;
- this plan's Phase 4.

This plan's Invariant moves into a platform architecture document. This
repository's `docs/README.md` keeps the platform plans the engine depends on
(Nitro, the desktop foundations, the terminal, and the GPU plan) and says
where the engine's plans live.

**Samples and games.**

- Cutaway moves to `NucleusGPU`. `nucleus-os/samples` holds only samples of
  the open platform; a sample that comes to depend on the engine moves to the
  engine repository's `samples/`.
- Homo Infinitus moves its GPU dependency to `NucleusGPU`.

Gate:

- A fresh clone of the engine repository, on a machine with no Nucleus
  checkout, builds against the published SDK and passes the shader-library
  tests.
- This repository builds and passes its tests with no engine module.
- The samples check builds Cutaway against `NucleusGPU`.
- Homo Infinitus builds against the published SDK.

## Phase 4 — Deliver the engine to licensees

**The release.** The engine repository's CI generates each engine release
from a verified revision of its `main`:

- `nucleus.engine`, the Swift package of the engine's runtime targets,
  depending on `nucleus-sdk` by URL at the exact version the engine pins;
- the `@nucleus-engine` npm packages, depending on the `@nucleus-os` packages
  at that SDK version.

The release holds no closed-tier target, and it carries the third-party
notices of everything it contains.

**The registry.** The engine registry is an R2 bucket behind a Cloudflare
Worker on Nucleus's own domain, both defined in the engine repository.

- **Publication.** The release job writes each release into the bucket:
  - the Swift source archive with its checksum, the manifest, and the release
    metadata;
  - the npm tarballs;
  - from Phase 8 of the projects and editor plan on, the signed tools and
    editor;
  - last, the listings that name them, so no listing names an object that is
    not yet readable.

  Only that job holds the bucket's write credential, through an environment
  restricted to `main`.
- **Serving.** The Worker is read-only and serves:
  - SwiftPM's registry protocol: release listings, release metadata,
    manifests, source archives, identifier lookup, and login;
  - npm's package metadata and tarballs;
  - the tool and editor downloads.

  It serves an object only to a request that carries a live token. R2
  serves the bytes, so downloads cost nothing per gigabyte.
- **Tokens.** The account service issues a token when a licensee accepts the
  license and writes only its hash to Workers KV, where the Worker looks it
  up. The token names its licensee. Ending the license deletes the entry.

**Projects.**

- Signing in stores the token through `swift package-registry login` for
  SwiftPM and the user's npm configuration for the `@nucleus-engine` scope,
  which Bun reads.
- The engine's tools write each project's registry configuration.
- A project's `native/` package declares
  `.package(id: "nucleus.engine", exact:)`, which resolves alike in project
  builds, SwiftPM, and sourcekit-lsp.

Gate:

- On a clean Mac with no Nucleus checkout, signing in with a licensee's token
  and creating and running the template project resolves the engine from the
  registry.
- Bun installs the `@nucleus-engine` packages from the registry.
- The release contains no closed-tier target.
- A request with no token or a revoked token receives no object, and
  resolution then fails asking the licensee to sign in.
- A release whose objects are only partly written appears in no listing.
