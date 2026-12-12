# Linux build and test fault observations

Capture the first failing process, stage log, toolchain, target, revision,
task identity, concurrent suites, signal and any backtrace before retrying.
Follow the [diagnostic artifact contract](../../collider/ci-diagnostic-artifacts-contract.md).
A recurrence on native x86_64 requires fresh evidence. The two crashes
below occurred in the retired arm64 container build.

## Build planning

On 2026-09-08 independent SwiftPM tasks failed with status 139 during
planning on the same revision. A captured stack pointed to
`_dispatch_event_loop_drain` on libdispatch's manager thread. An active
compiler planning frame on another thread did not identify the fault.
One CI instance emitted no backtrace. Compare the failing thread and
task across runs before attributing a new crash to this observation.
Preserve the original logs even when an incremental retry passes.

## Test execution

Run `2026-09-09T05-40-51.737Z-72493` at 932d5b62 lost the Fabric test
runner to signal 11 during concurrent suites. The truncated xUnit report
was secondary. No stack identified a cause. The retired test target gives
no basis for diagnosing a current failure. Identify unfinished tests,
retain concurrent execution details and distinguish a first-party race
from an underlying runtime fault before drawing conclusions.

## NVIDIA stops listing its GPU after eleven instances

In a process with no reachable X display, NVIDIA's Vulkan driver (observed
with 620.73.04 on an RTX 4070 Ti) enumerates its GPU for the first eleven
`VkInstance`s and then stops: later instances see only the other ICDs, and
device selection fails with "no Vulkan device matched the selected DRM node".
Destroying each instance first makes no difference, the process's descriptor
and thread counts stay flat, and a new process starts afresh. A bare C loop
reproduces it with `DISPLAY` unset or naming a display that does not exist,
and survives 300 instances with `DISPLAY` set.

The [resource lifetime contract](../../architecture/nucleus-runtime-architecture.md#resource-lifetime)
keeps loaded driver libraries resident across Vulkan instances. Check
`gpuHeadless_devicesSurviveManyInstances` in the
[renderer resource tests](../../../compositor/compositor-core/Tests/NucleusCompositorRendererLinuxTests/NucleusVulkanResourcesTests.swift)
when investigating a recurrence. Record loader and driver versions, display
availability, device counts and process lifetime. A fresh process can mask
the failure.
