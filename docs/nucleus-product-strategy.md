# Nucleus product strategy

## Invariant

Engineering sequence follows technical dependencies, correctness,
architectural quality and maintainability. Product decisions use the
evidence engineering produces. A launch date, audience opportunity or
fundraising milestone has no authority to reorder work, shrink a migration
or add a prerequisite to the [engineering roadmap](README.md#active-execution-plans).

## First flagship

Introduce Nucleus to a broad audience through its Linux Wayland compositor
and the desktop experience around it. A person should want to use the
desktop for its own merits even if they never build software with Nucleus.
The [desktop vision](nucleus-desktop-vision.md) defines that experience.

Start with Linux users who care about interaction, display quality and
application compatibility and can describe their hardware and workflows.
Show ordinary work on real machines. Demonstrate a mixed-refresh desktop,
a game alongside other applications, a video call with screen sharing and
recovery after a display change. Publish limitations with the results.
Use the [launch plan](compositor-launch-plan.md) to decide when a preview
or stable recommendation is warranted.

## Platform and engine

Keep desktop support and participation open to all users. Offer separate
opt-in updates on the platform and future products. Publish reproducible
demonstrations, developer examples and compatibility results.

The SDK serves independent applications. A separate commercial engine
can build on the same public interfaces. The [product boundary](nucleus-engine-product-boundary-plan.md)
keeps platform development independent of private work. Technical SDK
publication follows its own qualification requirements.
