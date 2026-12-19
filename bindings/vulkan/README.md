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
consuming target. The [binding plan](../../docs/graphics/swift-vulkan-bindings-plan.md)
owns the migration to scoped structures and typed command calls.

## Regenerating the bindings

The generated `Sources/Vulkan/Vulkan.swift` is committed. Update the
vendored headers, `third-party/vk.xml` and `third-party/VULKAN_HEADERS_VERSION`
together. Regenerate on the macOS build role.

```sh
collider generate vulkan
```

Follow [binding qualification](../../docs/graphics/swift-vulkan-qualification.md)
for generation, target ABI and runtime checks. Keep renderer device
requirements and submission policy in the consuming adapter.
