# swift-vulkan

Swift bindings, built as a Collider framework, for the [Vulkan](https://www.vulkan.org/) API,
generated from the Khronos registry (`vk.xml`).

- **`Vulkan`** — the generated typed Swift API: scoped enums, option sets,
  typed handles, per-object dispatch tables (`VK.InstanceDispatch` /
  `VK.DeviceDispatch`). Select commands with the matching dispatch table's
  `Command` cases and check `firstMissing` before use. Device feature queries
  and enablement borrow imported structures through `VulkanFeatureChain`.
  Use the generated `VK.withInput`, `VK.withOutput` and
  `VK.withPlaneBindings` overloads for extension chains. Their views
  are nonescapable. Extract a raw pointer only for a synchronous C call
  that retains no addresses. Keep callbacks and user data alive separately.
  Includes a hand-written ergonomics layer
  (`VulkanErgonomics.swift`): `VkOwned<T>` RAII wrapper,
  `VkOwnedImageBox`, `VK.loadBaseDispatch()`, `VkEnumerate.array()`,
  `withCStringArray()`, and device-child resource constructors.
- **`VulkanC`** — the raw C API (`vulkan_core.h`). The Khronos
  [Vulkan-Headers](https://github.com/KhronosGroup/Vulkan-Headers) are vendored
  (`v1.4.350`), so importers resolve `<vulkan/vulkan_core.h>` with no `-I` flags and
  the package builds with no system Vulkan SDK. Only the loader (`libvulkan`) is
  linked. Android / Wayland surface extensions are behind platform guards.

Declare direct imports of `Vulkan` and `VulkanC` in the
[Collider catalog](../../collider/internal/modules/bindings.go) for each
consuming target. The [rendering pipeline](../../docs/graphics/rendering-pipeline-plan.md#phase-1--encode-a-real-copy-and-freeze-the-controls)
adds the typed command calls with their first consumers.

## Ownership

Swift expresses a Vulkan command with the same arguments, lifetime and
cost as a direct call through the C function pointer. Make invalid
combinations hard to construct, and keep obligations that need knowledge
of other commands explicit at the call site.

| Owner | Responsibility |
| --- | --- |
| `VulkanC` | Vendored C layout, calling conventions, platform declarations and loader ABI |
| `VulkanGen` | Interpret the matching registry and generate Swift declarations and checked call boundaries |
| `Vulkan` | Typed identities, scoped borrows, dispatch, result values and structural ownership |
| Platform integration | Native surface lifetime, presentation and image exchange requirements, evidence for queue selection |
| Vulkan renderer backend | Requirements, capability negotiation, device creation, imports, barriers, physical resources and encoding |
| Render device owner | Queue access, submission order, completion and retirement across Graphite and native work |
| [GPU platform](../../docs/graphics/nucleus-gpu-plan.md) | General device capabilities and shader tools for independent consumers |

- Keep the API at `package` visibility or narrower and independent of
  graphics policy, hosts, Skia and the public GPU abstraction. Generate
  once for all targets, driven by each target's platform guards and not
  by the host running the generator.
- Replace silent substitution, name collisions and skipped commands with
  diagnostics naming the declaration. Record which declarations have raw
  access only and why.
- Give the renderer one declaration per capability, and derive the query,
  selection predicate, enable set and diagnostic from it. An unused
  feature never vetoes selection. Enable a feature with its first
  consumer.
- Migrate every consumer of a replaced API together.

## Regenerating the bindings

The generated `Sources/Vulkan/Vulkan.swift` is committed. Update the
vendored headers, `third-party/vk.xml` and `third-party/VULKAN_HEADERS_VERSION`
together. Regenerate on either a Mac or Linux.

```sh
collider generate vulkan
```

Follow [binding qualification](../../docs/graphics/swift-vulkan-qualification.md)
for generation, target ABI and runtime checks. Keep renderer device
requirements and submission policy in the consuming adapter.
