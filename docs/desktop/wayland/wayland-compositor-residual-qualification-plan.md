# Wayland compositor residual qualification plan

Status: complete.

The [runtime architecture](../../architecture/nucleus-runtime-architecture.md)
owns the rules for lifecycles, output changes and presentation. The evidence
and what stays unobserved are in the owning records:

- [Compositor hardware qualification](../compositor/compositor-hardware-qualification.md#coverage-by-scenario)
  covers displays, sessions and loss, with the physical runs.
- [Wayland server qualification](wayland-server-qualification.md) covers
  applications and the protocol.
- [Combined lifecycle](../desktop-handoff-qualification.md#combined-lifecycle)
  covers shutdown, revocation, the lock and device loss together.
