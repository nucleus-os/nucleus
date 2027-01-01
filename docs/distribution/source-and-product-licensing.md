# Source and product licensing

## Product boundaries

The platform owns reusable applications, desktop, GPU and developer
infrastructure. The separate private repository owns engine-specific
implementation, tools, product design and commercial planning. The private consumer owns its shaders and tests.
The [platform](../../LICENSE) and samples use Apache-2.0. The
[compositor](../../desktop/compositor/NOTICE) and [shell](../../desktop/shell/NOTICE)
use GPL-3.0-only. Keep both products out of SDK dependency closures.

The public platform builds, tests and ships independently. It consumes
no private source, paths, artifacts, credentials or fixtures. External
products use documented SDK interfaces. A capability they need belongs
here only when it serves general applications and has an independent
public consumer. Keep product-specific acceptance tests with the product.

The [Web application target](../platforms/web/bitmeadow-web-platform-plan.md)
and any reusable native WebGPU support belong to the platform. Use
independent shaders, fonts and scenes in the public trials. Include
redistributed Wasm runtimes, generated JS glue, ports, codecs and assets
in the dependency and license inventory. No engine export work gates
a portable application.

The [browser package inventory](../../platforms/web/Package/licenses/components.txt)
travels with the application. Collider collects the platform terms,
the linked Skia dependencies, Swift, JavaScriptKit, font notices,
the Emscripten and LLVM runtime texts, musl and the WebGPU port terms.
Keep these separate from the native SDK inventory. Recheck them when
changing the archives, runtime, port, font or shader inputs.

## Rights and notices

The first-party review covered all 1,674 commits through `08ed6c60`
and all three samples commits through `d8ec6a7`. The author names
Madeline, Maddy and Maddy Lane identify one contributor. Co-author
trailers identify Claude assistance. Madeline Lane, the sole member of
Noesis Reality LLC, confirmed authority for both repositories, including
the GPU sample's original OpenGL work and its port, and authorized Apache 2.0
for original contributions. The [resource record](https://github.com/bitmeadowhq/samples/blob/5e4c803/cutaway/Sources/CutawayScene/resources/SOURCES)
retains the CC0 origins of the textures and base mesh. The change
preserves third-party terms and does not alter earlier distributions.

Revision `d425d750` applied Apache-2.0 to all original sources.
The owner subsequently specified GPL-3.0-only for both desktop products.
This applies to BitmeadowCompositor, BitmeadowShell, the shell PAM helper
and original code in `desktop/compositor/`, except its `tools/`, and
`desktop/shell/`. Prior grants remain in place. Shared frameworks, client
bindings and session infrastructure retain their separate terms.

The [inventory](../../third-party/inventory.json) ties the four gitlinks,
Skia dependencies and merged archives, Swift packages, Vulkan files,
Wayland protocols and generated bindings to upstream terms. Preserve
the complete [notice texts](../../third-party/notices/) at the pinned
revisions. `tools/check-hygiene.sh licenses` compares the inventory to
the checkout and the three Skia configurations. Its negative control
removes Expat and requires a diagnostic. The SDK and each Linux
development prefix install the root license, notice and collected
third-party notices. Each desktop prefix also installs its own GPLv3
text and product notice. Keep the warranty disclaimer before downloads and
installation instructions.

GitHub identified both root licenses as Apache-2.0. The Linux SDK
consumer and release check passed. The staged SDK, compositor and shell
archives contained the root license, notice and collected terms. [Linux distribution](../distribution/linux-package-distribution-and-update-plan.md)
owns inspection of native packages and download pages when those
channels exist. No package manager artifact is produced today.

## Build inputs

Collider's [Linux environment](../collider/collider-architecture.md#linux-environment)
reads upstream's own bytes, pinned by digest, and publishes none of them.
Every host acquires them from their origins.

The Android NDK, platform and build tools come under the Android Software
Development Kit License Agreement, whose clause 3.4 forbids copying and
redistributing them except where a component's own licence requires it.
The pinned headless browser is Google Chrome under Google's terms of
service. Ubuntu's packages carry their own licences, among them copyleft
programs whose terms attach source duties to every copy. The Maven
repository of the Android build holds 320 components whose terms no review
has covered.

Review a tree's terms and meet the notice and source duties of everything
in it before a change that publishes one.

## Application dependencies

The Linux client links statically. The [Wayland generator](../desktop/wayland/swift-wayland-architecture.md#generated-surface)
keeps the KDE blur and app-menu protocols under LGPL-2.1-or-later in
server dispatch. Only the compositor prefix includes their notices.

The SDK checks target licenses over each product's dependency closure.
The closure follows imports of every use, runtime helpers and the other
members of a shared link unit. It refuses every module under
`desktop/compositor/` and `desktop/shell/`.
The hygiene check also covers the Linux desktop and session products.
Both reject unreviewed terms. The negative controls select KDE blur in
each client target and introduce server dispatch, compositor policy,
shell UI and the PAM helper as SDK dependencies. They also introduce
each declared module of both products and a product module behind a
transitive, link-only, header, native, executable and shared-unit edge.

The Linux and macOS SDK closure checks passed. The staged Linux SDK
excluded both desktop licenses and the KDE terms. Each installed prefix
contained its product license and notice. All 271 compositor Wayland tests
passed, including blur and independent app-menu dispatch. The desktop
does not advertise app menus. Client loopback, window input, pasteboard
and Linux host integration passed with the reduced protocol set.

For GPU consumer checks and the published product migration, see
[GPU product and viewport qualification](../architecture/system-architecture-qualification.md#gpu-product-and-viewport).
