# Pinned Xcode on Hosted macOS Runners

Status: research. No plan adopts this. Hosted macOS jobs use an Xcode that the
runner image installs.

## Question

Can a GitHub-hosted macOS job use an Xcode the project supplies, including a
beta, instead of the Xcodes the runner image installs?

## Findings

It can. Hosted runners grant passwordless `sudo`, so a job can download a
pinned Xcode archive, unpack it, select it through `DEVELOPER_DIR` or
`xcode-select`, accept the license, and run `xcodebuild -runFirstLaunch`. The
samples check already fetches the Metal toolchain on a hosted runner with
`xcodebuild -downloadComponent MetalToolchain`. A new Xcode, betas included,
normally runs on the previous major macOS at a recent point release.

What pinning would buy:

- One exact toolchain for CI and every developer, declared as a host-acquired
  input with a digest, which keeps fetched products' task identities matching
  across machines.
- Independence from when GitHub adds a new Xcode to its images, and from
  changes or removals of the images' Xcodes.
- Building against a beta SDK before GitHub ships it.

What it costs:

- **Licensing.** Apple's Xcode agreement does not permit redistribution, and
  Apple's downloads require an interactive Apple ID with two-factor sign-in.
  The archive would therefore live in private storage that only the workflow
  reaches, through OIDC federation, never as a public release asset or public
  package. Whether installing it on a GitHub-hosted Mac counts as a computer
  the project controls is unsettled.
- **Size.** An Xcode archive is several gigabytes compressed and over ten
  installed. That is most of the repository's default Actions cache, so each
  job downloads it from the private store, and expanding a `.xip` in every job
  is slow. The archive would be repacked once in a form that unpacks quickly.
- **Disk.** It competes for a standard macOS runner's disk with the fetched
  products and the build.
- **The OS still gates tests.** A beta Xcode on the shipping macOS compiles
  against the new SDK but cannot run tests that need the new OS. Until GitHub
  ships a beta macOS image, beta-OS testing stays manual on the maintainer's
  own machine.
- **Contributors.** A pinned, privately stored Xcode is one a contributor
  cannot obtain the same way, while the image's Xcode is the one any
  contributor installs from Apple. Using the image's Xcode keeps CI on a
  toolchain contributors already have.

## Position

Hosted macOS jobs use the newest Xcode the runner image installs, and the macOS
toolchain floor moves when GitHub's images move. Revisit pinning if waiting for
an image Xcode blocks adopting a toolchain the project requires.
