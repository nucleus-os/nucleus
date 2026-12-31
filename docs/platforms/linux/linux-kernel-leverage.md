# Linux kernel research

The April 2026 survey identified the following questions. Recheck the
supported kernel, driver and hardware before opening an experiment.
The [engineering sequence](../../README.md#active-execution-plans) owns priorities.

## What would justify another experiment?

| Area | Trigger and comparison |
| --- | --- |
| CPU scheduling | Follow [service budgets](../../desktop/desktop-handoff-qualification.md#service-budgets). Attribute missed deadlines to runnable delay before comparing ordinary scheduling with placement, PREEMPT_RT or sched_ext. Include unrelated application progress, power and recovery. |
| DRM plane color | The [output color contract](../../architecture/bitmeadow-runtime-architecture.md#output-color) already covers this path. Reopen for a newly supported pipeline shape or a measured parity failure. |
| Async page flips | Require a workload that accepts tearing, explicit user policy, correct release and measured end-to-end improvement over the supported presentation paths. |
| Wayland I/O | Keep the Swift server’s bounded nonblocking recvmsg loop. Compare multishot receives and registered buffers only if socket work dominates the [server workload](../../graphics/render-benchmarking.md#wayland-protocol-measurements). Verify stream and descriptor order, cancellation, resource bounds and fairness on equivalent traffic. |
| Synchronization | Investigate io_uring futex integration only when traces isolate wake overhead. Preserve lock visibility to sanitizers, cancellation and shutdown behavior. |
| GPU submission | Evaluate driver-specific user queues only through a supported graphics interface with measured submission overhead and device recovery evidence. |
| Process isolation | Evaluate Landlock, memory sealing, descriptor-based process identity and filtering against an explicit resource and authority model. Preserve [supervision](../../desktop/session/bitmeadow-session-contract.md), required runtime mappings and supported toolchains. |

Record the tested machine, kernel and driver versions, workload, control,
regressions and rejected alternatives. A dated survey cannot establish
current availability or justify a permanent dependency.

## Sources

Primary references:

- [sched_ext upstream repository (sched-ext/scx)](https://github.com/sched-ext/scx)
- [sched_ext documentation in mainline](https://www.kernel.org/doc/html/latest/scheduler/sched-ext.html)
- [PREEMPT_RT mainline merge coverage (LWN)](https://lwn.net/Articles/957123/)
- [io_uring futex ops (LWN, 6.7 cycle)](https://lwn.net/Articles/941090/)
- [AMDGPU userq introduction (Phoronix, 6.13 cycle)](https://www.phoronix.com/news/AMDGPU-User-Queues)
- [Landlock v6 (kernel.org docs)](https://www.kernel.org/doc/html/latest/userspace-api/landlock.html)
- [`mseal()` system call (LWN)](https://lwn.net/Articles/954936/)
- [DRM async atomic page flip (Phoronix, 6.8 coverage)](https://www.phoronix.com/news/DRM-Async-Page-Flip-Atomic)

Verify every URL before citing in shipping content; coverage churns and articles get reorganized.
