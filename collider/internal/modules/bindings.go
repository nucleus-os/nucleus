package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var bindingsModules = []Module{
	{Name: "TracyBridge", Kind: CLibrary, Path: "bindings/tracy/Sources/TracyBridge", HeaderSearch: []string{"../../../../swift-tracy/third-party/tracy/public"}, Link: []Setting{When([]Platform{Linux}, "-lpthread"), All("-ldl")}},
	{Name: "Tracy", Kind: Library, Path: "bindings/tracy/Sources/Tracy", Imports: Imports("TracyBridge")},
	{Name: "VulkanC", Kind: SystemLibrary, Path: "bindings/vulkan/Sources/VulkanC"},
	{Name: "Vulkan", Kind: Library, Path: "bindings/vulkan/Sources/Vulkan", Imports: Imports("VulkanC")},
	{Name: "TracyTests", Kind: TestSuite, Path: "bindings/tracy/Tests/TracyTests", Imports: Imports("Tracy"), Platforms: []Platform{Linux}},
	{Name: "VulkanProbeC", Kind: CLibrary, Path: "bindings/vulkan/Tests/VulkanProbeC", Imports: Imports("VulkanC"), Platforms: []Platform{Linux}},
	{Name: "VulkanTests", Kind: TestSuite, Path: "bindings/vulkan/Tests/VulkanTests", Imports: Imports("Vulkan", "VulkanC", "VulkanProbeC"), Platforms: []Platform{Linux}},
}
