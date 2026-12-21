package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var windowsModules = []Module{
	{Name: "WindowsHostC", Domain: "platform", Kind: CLibrary, Path: "platforms/windows/Sources/WindowsHostC", Targets: []Platform{Windows}},
	{Name: "WindowsPresentation", Domain: "windows-presentation", Kind: Library, Path: "platforms/windows/Sources/WindowsPresentation", Imports: Imports("NucleusPresentation", "NucleusRendering", "NucleusApp", "AppHostBundle", "Layers", "RenderHost", "RenderModel", "Renderer", "RendererVulkan", "Vulkan", "VulkanC", "TextBackend", "NucleusUI", "NucleusDiagnostics"), Upcoming: []string{"InternalImportsByDefault"}, Cxx: true, Targets: []Platform{Windows}},
	// Win32 input messages to NucleusUI events: what the host reads of a
	// message, and the pure translation of it, which test on a Windows
	// runner without a GPU or Skia.
	{Name: "WindowsInput", Domain: "host", Kind: Library, Path: "platforms/windows/Sources/WindowsInput", Imports: Imports("NucleusInput", "NucleusUI"), Upcoming: []string{"InternalImportsByDefault"}, Targets: []Platform{Windows}},
	{Name: "WindowsInputTests", Domain: "validation", Kind: TestSuite, Path: "platforms/windows/Tests/WindowsInputTests", Imports: Imports("WindowsInput", "NucleusInput", "NucleusUI"), Platforms: []Platform{Windows}},
	{Name: "WindowsHost", Domain: "host", Kind: Library, Path: "platforms/windows/Sources/WindowsHost", Imports: Imports("NucleusApp", "NucleusUI", "Layers", "NucleusPresentation", "NucleusRendering", "NucleusSynchronization", "WindowsInput", "WindowsPresentation", "WindowsHostC", "NucleusDiagnostics"), Upcoming: []string{"InternalImportsByDefault"}, Cxx: true, Targets: []Platform{Windows}},
}
