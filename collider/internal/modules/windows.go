package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var windowsModules = []Module{
	{Name: "WindowsHostC", Domain: "platform", Kind: CLibrary, Path: "platforms/windows/Sources/WindowsHostC", Targets: []Platform{Windows}},
	{Name: "WindowsPresentation", Domain: "windows-presentation", Kind: Library, Path: "platforms/windows/Sources/WindowsPresentation", Imports: Imports("NucleusPresentation", "NucleusRendering", "NucleusApp", "AppHostBundle", "Layers", "RenderHost", "RenderModel", "Renderer", "RendererVulkan", "Vulkan", "VulkanC", "TextBackend", "NucleusUI", "NucleusDiagnostics"), Upcoming: []string{"InternalImportsByDefault"}, Cxx: true, Targets: []Platform{Windows}},
	{Name: "WindowsHost", Domain: "host", Kind: Library, Path: "platforms/windows/Sources/WindowsHost", Imports: Imports("NucleusApp", "NucleusUI", "Layers", "NucleusPresentation", "NucleusRendering", "NucleusInput", "NucleusSynchronization", "WindowsPresentation", "WindowsHostC", "NucleusDiagnostics"), Upcoming: []string{"InternalImportsByDefault"}, Cxx: true, Targets: []Platform{Windows}},
}
