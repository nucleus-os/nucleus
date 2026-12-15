package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var bindingsModules = []Module{
	{Name: "TracyBridge", Domain: "instrumentation", Kind: CLibrary, Path: "bindings/tracy/Sources/TracyBridge", HeaderSearch: []string{"../../../../swift-tracy/third-party/tracy/public"}, Link: []Setting{When([]Platform{Linux}, "-lpthread"), All("-ldl")}},
	{Name: "Tracy", Domain: "instrumentation", Kind: Library, Path: "bindings/tracy/Sources/Tracy", Imports: Imports("TracyBridge")},
	{Name: "VulkanC", Domain: "vulkan-binding", Kind: SystemLibrary, Path: "bindings/vulkan/Sources/VulkanC", Targets: []Platform{Linux, Android}},
	{Name: "Vulkan", Domain: "vulkan-binding", Kind: Library, Path: "bindings/vulkan/Sources/Vulkan", Imports: Imports("VulkanC"), Targets: []Platform{Linux, Android}},
	{Name: "TracyTests", Domain: "validation", Kind: TestSuite, Path: "bindings/tracy/Tests/TracyTests", Imports: Imports("Tracy"), Platforms: []Platform{Linux}},
	{Name: "VulkanProbeC", Domain: "validation", Kind: CLibrary, Path: "bindings/vulkan/Tests/VulkanProbeC", Imports: Imports("VulkanC")},
	{Name: "VulkanTests", Domain: "validation", Kind: TestSuite, Path: "bindings/vulkan/Tests/VulkanTests", Imports: Imports("Vulkan", "VulkanC", "VulkanProbeC"), Platforms: []Platform{Linux}},
}
