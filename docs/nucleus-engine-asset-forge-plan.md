# Nucleus engine asset forge plan

Status: active.

## Invariant

Nucleus Forge is the engine's asset-production service. It generates
candidate models, materials, rigs, and images with the model servers its host
installs, processes and validates them, has them reviewed by vision
models and people, and publishes approved assets as immutable, versioned
manifests that engine projects pin. Generated assets are candidates until a
person or an explicit auto-approval policy approves them, and nothing
unpublished reaches a project.

- **Control plane and model servers.** `nucleus-forge` is the control plane: a
  Swift service of the engine's closed tier under the
  [engine product boundary plan](nucleus-engine-product-boundary-plan.md),
  built in the engine repository and delivered as a Linux package for the GPU
  host, run as systemd user units. It schedules, stores, validates, and
  publishes, and never runs inference. Every runtime that holds a model is a
  **model server**: a long-running process implementing one gRPC service
  (`health`, `capabilities`, `load`, `unload`, streaming inference with
  progress and outputs, cancellation, and deadlines) defined once in
  `forge/proto/`, with Swift and Python bindings generated from it.
  A model server process is the unit of residency: the forge frees a GPU by
  stopping the process that holds it.
- **Capabilities and model server packages.** The forge defines capabilities
  (`texture.tileable`, `texture.pbr_from_albedo`, `image.generate`,
  `image.remove_background`, `image.upscale`, `mesh.from_image`, `rig.auto`,
  `rig.skin`, `review.score`, and the Blender processing capabilities), each
  with typed inputs and outputs and the validation its outputs receive. Any
  model server advertising a capability can serve it. A model server is
  installed as a package: a manifest naming its capabilities, resource needs,
  licence records, and runtime, with its environment lock and its weights lock
  by digest. A host installs packages from pinned sources with `nucleus-forge
  servers add` and records them in its own configuration; the forge never
  assumes a particular model. Nucleus maintains a qualified set of reference
  packages in `forge/servers/` in the same format (Python generation
  servers in their own `uv` environments, a ComfyUI adapter, and the MLX review
  cascade), which hosts install by default and may replace.
- **Pipelines are data.** A pipeline is a declared graph of capabilities with
  its parameters and validation steps. Nucleus ships the material, prop, rig,
  and character pipelines; a host or a project adds its own the same way.
- **Any topology.** The control plane runs on Linux or macOS, and lanes run on
  any enrolled machine with any accelerator a model server supports. One Mac
  can run the whole forge with MLX and Metal model servers; a Linux host can
  serve CUDA or ROCm lanes; machines join by enrolling.
- **Hosted models are a host policy.** An adapter model server for a hosted
  model API is marked `hosted`, records the provider's terms in its licence
  records, and is the only kind of model server that reaches an external
  network during a job. A host admits hosted servers only when its
  configuration allows them; the default refuses them. Provenance marks every
  output a hosted server produced.
- **Installation.** The forge is delivered as a Linux package and a macOS
  package. A host installs a release and acquires model server environments
  and weights from their pinned locks; it never holds a Nucleus checkout.
- **Lanes.** Each model server registers as a lane with its machine, device,
  and capabilities. Machines contribute lanes: the GPU host its generation and
  helper lanes, the Mac its review lane, and any later machine enrolls more.
  The forge dispatches every pipeline stage, review included, to a lane; no
  model server polls the forge.
- **Transport and identity.** Within a machine, model servers listen on Unix
  domain sockets in a directory only the forge's account can open. Between
  machines, every connection is mutual TLS with certificates issued by the
  forge's private certificate authority. A certificate names its device and
  one role (`client` to submit, inspect, approve, and publish; `reviewer` and
  `lane` to serve model servers; `admin` to manage models and configuration),
  and the forge authorizes every call by role. A device enrolls by requesting
  a certificate with `nucleus forge enroll --role <role>`, which the host
  approves with `nucleus-forge enroll approve`; revocation is one command and
  the forge refuses revoked certificates. Trust never depends on the network
  path: the same certificates work on the local network or over a private
  overlay network. SSH remains only for host administration.
- **Public API.** Clients use the forge's HTTP API under `/v1` over the same
  mutual TLS. The forge and its clients ship from different builds and deploy
  independently, so the API and the model-server protocol carry versions;
  `NucleusForgeProtocol` defines the HTTP API's types once for the server and
  every Swift client, and the published JSON Schema is generated from them.
- **Storage.** SQLite in WAL mode is the authority for jobs, pipeline stages,
  attempts, candidates, processed assets, validation, annotations, reviews,
  published assets, manifests, the model registry, and metrics. Files live in a
  content-addressed store referenced by digest. Jobs survive restarts: on
  start, orphaned running jobs are retried or failed within bounded attempts,
  and every output is committed atomically. Submission is idempotent by key.
- **Identity.** A job produces candidates; processing derives processed assets
  that keep links to their sources; generated sources are immutable and
  retained. A candidate moves through `generated → processed → validated →
  reviewed → approved → published`, or ends `failed_validation`, `rejected`, or
  `failed`. Review and approval are per candidate. Publishing writes a new
  version of the asset and a new immutable manifest version; rollback writes a
  manifest pointing at an earlier version. Pruning never removes anything an
  approved or published asset or its provenance references.
- **Provenance.** Every output records its job and candidate, input digests,
  parameters, seed, prompts, style profile digest, model server kind with
  its environment lock digest, model server and lane, model names and weight
  digests, the forge build
  revision, the Blender script digests, the GPU lane, licence classes,
  validation results, annotations with the reviewing model and rubric, and
  review decisions. `provenance.json` travels with every published asset.
- **Licences gate publication.** Every model and tool records the licence of
  its code, its weights, its training data where stated, and any output
  restriction, classified `ok`, `restricted`, or `non-commercial`. Assets from a
  `non-commercial` model publish only as reference material, never into a
  production manifest; `restricted` sources are flagged in the manifest.
- **Projects own their art direction.** Style profiles, character templates
  and skeletons, reference images, and project Blender scripts are project
  files uploaded as content-addressed inputs. The forge holds no project
  knowledge and no project checkout.
- **Security.** Worker and Blender subprocesses take argument arrays and run
  with timeouts and resource limits. Uploads are type- and size-checked and
  paths are canonicalized against traversal and symlink escape. Weights prefer
  `.safetensors`; pickle checkpoints load only from official sources and are
  flagged. Running an uploaded Blender script is a privileged job kind, off
  unless enabled in the host configuration, and logged. ComfyUI custom nodes
  are pinned and reviewed, and its manager's automatic installs stay disabled.

The engine's asset-import contract (engine core Phase 3) defines a valid
model. The forge links `EngineAsset` and validates every model candidate
against the contract and by test-cooking it before review.

## Phase 1 — Build the service core

The engine repository's `forge/` holds `NucleusForgeProtocol`, the
`nucleus-forge` service, and `NucleusForgeClient`. The service implements the
SQLite store, the content-addressed file store, idempotent job submission, the
candidate lifecycle, recovery after restart, lane registration, dispatch to
model servers over the gRPC protocol, and the read side of the API: version,
health, capabilities, lanes, jobs, candidates, and files. Mock model servers
with configurable duration, memory, and failure modes drive the tests over Unix
sockets and over mutual TLS. `nucleus forge` in the project tool is the client
CLI: enroll, submit, status, wait, candidates, and pull.

Gate: on the Linux test lanes, killing the service mid-job recovers the job to
completion or bounded failure; killing a mock model server mid-inference fails
or retries its stage within bounds; resubmitting with an idempotency key
returns the original job; the client round-trips every protocol type; a call
with a revoked certificate, or with a role that does not permit it, is
refused.

## Phase 2 — Install model server packages and deploy

Model server packages gain their manifest, installation with `nucleus-forge
servers add`, and verification of their locks. The engine repository builds
`nucleus-forge` for Linux x86_64 with systemd user units, packaged through
`collider-engine`'s `LinuxPackageAssembly`, and for macOS arm64 with launchd
agents. `nucleus-forge doctor` reports GPUs by UUID, driver and
CUDA versions, memory, disk, the firewall state, model server environments,
models, lanes, enrolled devices, and store integrity. `nucleus-forge envs
sync` materializes each model server's locked environment and `nucleus-forge models fetch` downloads the weights each
installed package locks, verified by digest, so outside hosted model servers
all network access happens in those two acquisition commands. Host configuration
declares the model servers each GPU may host by device UUID, the pinned
Blender release, the enabled privileged job kinds, and the address the mutual
TLS listener binds. Installation creates the certificate authority and the
host's own certificate. ComfyUI runs as one instance per GPU behind its adapter
server, reachable only through it.

Gate: a package declaring an undeclared licence field or an unpinned source is
refused at installation; a single Mac runs the control plane with a mock MLX
model server end to end; on the GPU host, the installed package's `doctor`
passes; the Mac
enrolls as a `client` and runs a mock model server on each GPU through the API
over the local network; an unenrolled machine's connection is refused; headless
Blender renders with Cycles on its lane.

## Phase 3 — Evaluate model servers and qualify the reference set

`nucleus-forge evaluate <capability>` runs every installed model server for a
capability over an evaluation set and records outputs, scores, timings, memory
peaks, and licence classes, so any host qualifies its own choices.
`forge/evaluation/` holds the reference evaluation set, which hosts
extend with their own items: round trips with a
known answer, rendering Cutaway fixtures from one view and reconstructing them
through image-to-3D, scored by shape distance, scale, silhouette, and texture;
two materials, one emissive; one humanoid and one creature for rigging; and
concept-art crops supplied by a project. Nucleus qualifies its reference packages
with it, running each candidate model over the set for its capability: tileable texture generation, PBR maps from
albedo, background removal, upscaling, image-to-3D, rigging in automatic and
fixed-skeleton modes, and decals. The results, with timings, memory peaks, and
licence classes, are recorded in `docs/nucleus-forge-model-qualification.md`,
which names the reference package kept for each capability.

Gate: every capability has a qualified reference package whose outputs and
licence class the qualification document records; a host-installed package is
evaluated and compared against the reference package on the same set.

## Phase 4 — Build the reference pipelines

Pipelines are declared graphs over capabilities; these are the ones Nucleus
ships.

- **Materials:** texture generation, then all PBR maps generated together from
  one source at one resolution, then a material preview.
- **Props:** generated source kept, cleanup, retopology for clean topology and
  UVs rather than a low triangle count, UV layout, baking every map including
  emission from the source onto the target, deterministic validation,
  import-contract validation and a test cook through `EngineAsset`, and Blender
  previews (turntable, wireframe, normals, material).
- **Rigs:** automatic rigging for creatures and skinning against a project
  skeleton, each producing pose-test sheets.
- **Characters:** a full-body image through background removal and image-to-3D,
  then the project's character template fitted to it in Blender, its colour and
  detail baked onto the template's UVs, and garments weighted from the body.
- **Style profiles:** a schema the forge validates, applied to prompts,
  references, palette constraints, and model settings, and recorded by digest.

Deterministic validation covers geometry (budgets, degenerate faces,
non-manifold edges, loose parts), UVs, textures (missing maps, sizes, colour
space and channel roles, texel density, normal-map convention, base colour free
of baked lighting), scale against the asset kind, rigs (unweighted vertices,
influence counts, skeleton compatibility), and LODs for skinned assets.

Gate: one prop, one material, and one creature rig run end to end from a
prompt to validated candidates with previews; a host-declared pipeline using
the same capabilities runs without forge changes; and a candidate violating each
validation rule is marked `failed_validation` with the rule named.

## Phase 5 — Schedule the GPUs

Each GPU has one resource manager through which jobs and explicit model loads,
unloads, and pins take locks and memory reservations sized by measured peaks
plus headroom; loading starts a model server process and unloading stops it,
so memory returns to its baseline. Heavy lanes run one large model at a time and batch jobs by kind
to limit model swaps, with aging so no kind starves and an interactive
priority. Light lanes evict idle light models when a Blender job needs the GPU.
Cancelling a job kills its process tree, cancels its dependent pipeline stages,
and releases its reservations. Metrics record queue wait, load time, run time,
and memory peak per job, and utilization, swaps, and load time lost per lane.

Gate: with mock model servers on the Linux test lanes, batching performs fewer swaps
than first-in-first-out on a mixed queue, a forced swap occurs at the maximum
wait, eviction frees a light lane for a Blender job, and reservations return to
baseline after cancellation; on the GPU host the same suite passes with real
models.

## Phase 6 — Review candidates

Review is a pipeline stage the forge dispatches to review lanes, and each
review records the model and rubric versions, failure probability, score,
category, tags, defects, and a note. `nucleus forge review serve` runs the
Mac's review model server, enrolled with the `reviewer` role: the vision-model
cascade on MLX, a small decision model over every candidate and a larger model
over the survivors, reading the failure probability from the model's own token
probabilities and ranking by rank average, and it reviews each stage's output
(concept images, raw meshes, rigs) before the next stage spends GPU time. It
reports itself unavailable while the engine's profiling and capture runs hold
the GPU, and the forge queues review stages until it returns. The forge
serves a candidate gallery to enrolled clients, sorted by annotation score with each
asset's top candidates expanded, filtered by score, category, defect, and state,
and approved or rejected from the keyboard. Auto-approval policies approve
low-stakes candidates on which every reviewer agrees; every human verdict is
recorded, and the cascade's thresholds are refit from them.

Gate: a batch is reviewed end to end by the cascade, shown ranked in the
gallery, and approved from the keyboard; an auto-approval policy approves only
candidates satisfying it; the cascade's ranking on the evaluation set matches
its recorded calibration.

## Phase 7 — Publish into projects

Approving a candidate and publishing it are separate commands: publishing
writes a versioned asset and a new manifest version, refuses `non-commercial`
sources for production manifests, and records the licence class. A project
pins the forge assets it uses in its forge lock file by name, version, and
digest; `nucleus` fetches them on the host and keeps their provenance beside
them. `nucleus forge` requests assets, lists candidates with their review
renders, and pins a published asset into the forge lock file, and the editor
of the [projects and editor plan](nucleus-engine-projects-and-editor-plan.md)
shows the candidate gallery as a panel of its own. Captures from
`nucleus capture asset` in the project's lighting
([content authoring](nucleus-engine-content-authoring-plan.md) Phase 2) are
posted as review renders; once the engine's Vulkan backend lands, the forge
renders them itself on its GPU host, and the cascade's failure probability
joins the capture metrics.

Gate: an agent requests a material through `nucleus forge`, inspects the
ranked candidates' captures in the project's lighting, and pins the chosen
one, a lock-file change the code editor's changes view shows; rolling the
asset back writes a manifest the project pins without regenerating anything.

## Phase 8 — Optimize throughput

Model loading is measured cold and warm before any cache beyond the page cache
is built, and a cache stage is added only where loading dominates job time.
Style profiles train per-profile LoRAs. When texture jobs are the bottleneck,
the light GPU keeps an image model resident as an evictable light model.

Gate: each optimization lands with before-and-after metrics from the forge's
own job and lane measurements showing its gain.
