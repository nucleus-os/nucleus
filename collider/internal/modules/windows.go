package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var windowsModules = []Module{
	{Name: "WindowsHostC", Domain: "platform", Kind: CLibrary, Path: "platforms/windows/Sources/WindowsHostC", Targets: []Platform{Windows}},
	{Name: "WindowsImages", Domain: "surface", Kind: Library, Path: "platforms/windows/Sources/WindowsImages", Imports: Imports("NucleusUI"), Upcoming: []string{"InternalImportsByDefault"}, Targets: []Platform{Windows}},
	{Name: "WindowsPresentation", Domain: "windows-presentation", Kind: Library, HiddenStorage: true, Path: "platforms/windows/Sources/WindowsPresentation", Imports: Imports("WindowsImages", "WindowsGraphicsLoader", "NucleusGraphics", "NucleusSynchronization", "NucleusPresentation", "NucleusRendering", "NucleusApp", "AppHostBundle", "FrameExecution", "Layers", "PaintingVulkan", "RenderHost", "RenderModel", "Renderer", "RendererVulkan", "SkiaGraphiteBridge", "Vulkan", "VulkanC", "TextBackend", "NucleusUI", "NucleusDiagnostics"), Upcoming: []string{"InternalImportsByDefault"}, Cxx: true, Targets: []Platform{Windows}},
	// Win32 values to and from NucleusUI: input messages, cursors, the
	// system appearance, clipboard text, IME composition and the
	// accessibility projection. Each is pure over what the host reads of
	// Windows, so it tests on a Windows runner without a GPU or Skia.
	{Name: "WindowsTranslation", Domain: "host", Kind: Library, Path: "platforms/windows/Sources/WindowsTranslation", Imports: Imports("NucleusGraphics", "NucleusInput", "NucleusUI"), Upcoming: []string{"InternalImportsByDefault"}, Targets: []Platform{Windows}},
	{Name: "WindowsTranslationTests", Domain: "validation", Kind: TestSuite, Path: "platforms/windows/Tests/WindowsTranslationTests", Imports: Imports("WindowsTranslation", "NucleusGraphics", "NucleusInput", "NucleusUI"), Platforms: []Platform{Windows}},
	{Name: "WindowsHost", Domain: "host", Kind: Library, Path: "platforms/windows/Sources/WindowsHost", Imports: Imports("NucleusApp", "NucleusUI", "NucleusSynchronization", "Layers", "NucleusPresentation", "WindowsTranslation", "WindowsPresentation", "WindowsHostC", "WindowsCOM", "WindowsUI", "WindowsUIC", "NucleusDiagnostics"), Upcoming: []string{"InternalImportsByDefault"}, Cxx: true, Targets: []Platform{Windows}},
}
