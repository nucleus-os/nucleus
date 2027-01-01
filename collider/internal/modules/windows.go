package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var windowsModules = []Module{
	{Name: "WindowsHostC", Domain: "platform", Kind: CLibrary, Path: "platforms/windows/Sources/WindowsHostC", Targets: []Platform{Windows}},
	{Name: "WindowsImages", Domain: "surface", Kind: Library, Path: "platforms/windows/Sources/WindowsImages", Imports: Imports("BitmeadowUI"), Upcoming: []string{"InternalImportsByDefault"}, Targets: []Platform{Windows}},
	{Name: "WindowsPresentation", Domain: "windows-presentation", Kind: Library, Path: "platforms/windows/Sources/WindowsPresentation", Imports: Imports("WindowsImages", "WindowsGraphicsLoader", "BitmeadowGraphics", "BitmeadowSynchronization", "BitmeadowPresentation", "BitmeadowRendering", "BitmeadowApp", "AppHostBundle", "FrameExecution", "Layers", "PaintingVulkan", "RenderHost", "RenderModel", "Renderer", "RendererVulkan", "SkiaGraphiteBridge", "Vulkan", "VulkanC", "TextBackend", "BitmeadowUI", "BitmeadowDiagnostics"), Upcoming: []string{"InternalImportsByDefault"}, Cxx: true, Targets: []Platform{Windows}},
	// Win32 values to and from BitmeadowUI: input messages, cursors, the
	// system appearance, clipboard text, IME composition and the
	// accessibility projection. Each is pure over what the host reads of
	// Windows, so it tests on a Windows runner without a GPU or Skia.
	{Name: "WindowsTranslation", Domain: "host", Kind: Library, Path: "platforms/windows/Sources/WindowsTranslation", Imports: Imports("BitmeadowGraphics", "BitmeadowInput", "BitmeadowUI"), Upcoming: []string{"InternalImportsByDefault"}, Targets: []Platform{Windows}},
	{Name: "WindowsTranslationTests", Domain: "validation", Kind: TestSuite, Path: "platforms/windows/Tests/WindowsTranslationTests", Imports: Imports("WindowsTranslation", "BitmeadowGraphics", "BitmeadowInput", "BitmeadowUI"), Platforms: []Platform{Windows}},
	{Name: "WindowsHost", Domain: "host", Kind: Library, Path: "platforms/windows/Sources/WindowsHost", Imports: Imports("BitmeadowApp", "BitmeadowUI", "BitmeadowSynchronization", "Layers", "BitmeadowPresentation", "WindowsTranslation", "WindowsPresentation", "WindowsHostC", "WindowsCOM", "WindowsUI", "WindowsUIC", "BitmeadowDiagnostics"), Upcoming: []string{"InternalImportsByDefault"}, Cxx: true, Targets: []Platform{Windows}},
}
