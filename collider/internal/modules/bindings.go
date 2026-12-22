package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var bindingsModules = []Module{
	{Name: "TracyBridge", Domain: "instrumentation", Kind: CLibrary, Path: "bindings/tracy/Sources/TracyBridge", Checkout: Checkout{Submodule: "third-party/tracy", Directory: "public"}, Link: []Setting{When([]Platform{Linux}, "-lpthread"), When([]Platform{Linux, MacOS, Android}, "-ldl"), When([]Platform{Windows}, "-lws2_32", "-ldbghelp", "-ladvapi32", "-luser32")}},
	{Name: "Tracy", Domain: "instrumentation", Kind: Library, Path: "bindings/tracy/Sources/Tracy", Imports: Imports("TracyBridge")},
	{Name: "WindowsCOM", Domain: "windows-binding", Kind: Library, Path: "bindings/windows/Sources/WindowsCOM", Targets: []Platform{Windows}},
	{Name: "WindowsGraphicsLoader", Domain: "windows-binding", Kind: CLibrary, Path: "bindings/windows/Sources/WindowsGraphicsLoader", Imports: Imports("VulkanC"), Targets: []Platform{Windows}},
	{Name: "WindowsGraphics", Domain: "windows-binding", Kind: Library, Path: "bindings/windows/Sources/WindowsGraphics", Imports: Imports("WindowsCOM"), Targets: []Platform{Windows}},
	{Name: "WindowsUIC", Domain: "windows-binding", Kind: SystemLibrary, Path: "bindings/windows/Sources/WindowsUIC", Targets: []Platform{Windows}},
	// Swift 6.4.4 cannot deserialize IDataObject.lpVtbl when it imports
	// DataObject's initializer into the C++ host. Keep COM storage local.
	{Name: "WindowsUI", Domain: "windows-binding", Kind: Library, HiddenStorage: true, Path: "bindings/windows/Sources/WindowsUI", Imports: Imports("WindowsCOM", "WindowsUIC"), Targets: []Platform{Windows}},
	{Name: "VulkanC", Domain: "vulkan-binding", Kind: SystemLibrary, Path: "bindings/vulkan/Sources/VulkanC", Targets: []Platform{Linux, Android, Windows}},
	{Name: "HardwareBufferC", Domain: "vulkan-binding", Kind: CLibrary, Path: "bindings/vulkan/Sources/HardwareBufferC", Targets: []Platform{Android}},
	{Name: "Vulkan", Domain: "vulkan-binding", Kind: Library, Path: "bindings/vulkan/Sources/Vulkan", Imports: []Import{{Name: "VulkanC"}, Only("HardwareBufferC", Android)}, Experimental: []string{"Lifetimes"}, Targets: []Platform{Linux, Android, Windows}},
	{Name: "TracyTests", Domain: "validation", Kind: TestSuite, Path: "bindings/tracy/Tests/TracyTests", Imports: Imports("Tracy"), Platforms: []Platform{Linux}},
	{Name: "VulkanProbeC", Domain: "validation", Kind: CLibrary, Path: "bindings/vulkan/Tests/VulkanProbeC", Imports: Imports("VulkanC")},
	{Name: "VulkanDeviceLossLayer", Domain: "validation", Kind: CLibrary, Path: "bindings/vulkan/Tests/VulkanDeviceLossLayer", Imports: Imports("VulkanC")},
	{Name: "VulkanTests", Domain: "validation", Kind: TestSuite, Path: "bindings/vulkan/Tests/VulkanTests", Imports: Imports("Vulkan", "VulkanC", "VulkanProbeC"), Platforms: []Platform{Linux}},
}
