# Bitmeadow product strategy

## Invariant

Engineering sequence follows technical dependencies, correctness,
architectural quality and maintainability. Product decisions use the
evidence engineering produces. A launch date, audience opportunity or
fundraising milestone has no authority to reorder work, shrink a migration
or add a prerequisite to the [engineering roadmap](../README.md#active-execution-plans).

## First flagship

Introduce the Linux Wayland compositor as the first independent flagship
of Bitmeadow. Offer the first-party shell with it as the
default desktop experience. A person should want to use the
desktop for its own merits even if they never build software with Bitmeadow.
The [desktop vision](bitmeadow-desktop-vision.md) defines that experience.

Start with Linux users who care about interaction, display quality and
application compatibility and can describe their hardware and workflows.
Show ordinary work on real machines. Demonstrate a mixed-refresh desktop,
a game alongside other applications, a video call with screen sharing and
recovery after a display change. Publish limitations with the results.
Use the [launch plan](compositor-launch-plan.md) to decide when a preview
or stable recommendation is warranted.

## Two independent desktop products

The compositor demonstrates window management, display correctness and
responsiveness. Users can pair it with another compatible shell. The
first-party shell demonstrates how applications use the platform for
everyday interactions. Qualify both the independent compositor and the
integrated desktop. A stable compositor can be recommended before a shell
UI migration. Describe the shell actually tested in every demonstration.

The [shell plan](../desktop/shell/nitroui-shell-plan.md) targets a primarily React and
TypeScript shell. NitroUI exposes native Swift BitmeadowUI views. React
orchestrates the experience and composes routine UI alongside specialized
Swift views in the same tree. Everyday shell use exercises both BitmeadowUI
and its NitroUI integration. Require equivalent behavior, security, recovery
and performance before switching the installed shell. Feed reusable improvements
back into the SDK through independent examples. A downstream engine can
use those improvements without acquiring desktop dependencies.

## Platform and engine

Keep desktop support and participation open to all users. Offer separate
opt-in updates on the platform and future products. Publish reproducible
demonstrations, developer examples and compatibility results.

The SDK serves independent applications. A separate commercial engine
can build on the same public interfaces. The [product boundary](../distribution/source-and-product-licensing.md)
keeps platform development independent of private work. Technical SDK
publication follows its own qualification requirements.
