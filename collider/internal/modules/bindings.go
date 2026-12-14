package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var bindingsModules = []Module{
	{Name: "TracyBridge", Kind: CLibrary, Path: "swift-tracy/Sources/TracyBridge", HeaderSearch: []string{"../../third-party/tracy/public"}, Link: []Setting{When([]Platform{Linux}, "-lpthread"), All("-ldl")}},
	{Name: "Tracy", Kind: Library, Path: "swift-tracy/Sources/Tracy", Imports: Imports("TracyBridge")},
	{Name: "VulkanC", Kind: SystemLibrary, Path: "swift-vulkan/Sources/VulkanC"},
	{Name: "Vulkan", Kind: Library, Path: "swift-vulkan/Sources/Vulkan", Imports: Imports("VulkanC")},
	{Name: "TracyTests", Kind: TestSuite, Path: "swift-tracy/Tests/TracyTests", Imports: Imports("Tracy"), Platforms: []Platform{Linux}},
	{Name: "VulkanProbeC", Kind: CLibrary, Path: "swift-vulkan/Tests/VulkanProbeC", Imports: Imports("VulkanC"), Platforms: []Platform{Linux}},
	{Name: "VulkanTests", Kind: TestSuite, Path: "swift-vulkan/Tests/VulkanTests", Imports: Imports("Vulkan", "VulkanC", "VulkanProbeC"), Platforms: []Platform{Linux}},
}
