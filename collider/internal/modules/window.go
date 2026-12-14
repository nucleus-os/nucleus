package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var windowModules = []Module{
	{Name: "NucleusWindowClientContracts", Kind: Library, Public: true, Path: "window-client/Sources/NucleusWindowClientContracts"},
	{Name: "NucleusWindowClientProcessC", Kind: CLibrary, Path: "window-client/Sources/NucleusWindowClientProcessC"},
	{Name: "NucleusWindowClientRuntime", Kind: Library, Path: "window-client/Sources/NucleusWindowClientRuntime", Imports: Imports("NucleusLinuxPrimitives")},
	{Name: "NucleusWindowClientXkbC", Kind: SystemLibrary, Path: "window-client/Sources/NucleusWindowClientXkbC"},
	{Name: "NucleusWindowClientWayland", Kind: Library, Public: true, Path: "window-client/Sources/NucleusWindowClientWayland", Imports: Imports("NucleusGeometry", "NucleusInput", "NucleusAppHostProtocols", "NucleusWindowClientContracts", "NucleusWindowClientXkbC", "NucleusWindowClientRuntime", "WaylandClientDispatch", "WaylandClient", "WaylandProtocolTypes", "WaylandProtocolsC", "NucleusTypes", "NucleusDiagnostics"), Upcoming: []string{"InternalImportsByDefault"}, Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "NucleusWindowClientRender", Kind: Library, Path: "window-client/Sources/NucleusWindowClientRender", Imports: Imports("NucleusAppHostProtocols", "NucleusWindowClientWayland", "WaylandClientDispatch", "NucleusDmaBuf", "NucleusRenderModel", "NucleusRenderer", "NucleusRendererVulkan", "NucleusUI", "VulkanC", "Tracy", "NucleusDrm", "WaylandProtocolTypes", "NucleusDiagnostics"), Cxx: true},
	{Name: "NucleusWindowClientHost", Kind: Library, Public: true, Path: "window-client/Sources/NucleusWindowClientHost", Imports: Imports("NucleusSynchronization", "NucleusAppHostBundle", "NucleusAppHostProtocols", "NucleusDiagnostics", "NucleusLinuxReactor", "NucleusRenderModel", "NucleusTextBackend", "NucleusUI", "NucleusWindowClientContracts", "NucleusWindowClientProcessC", "NucleusWindowClientRender", "NucleusWindowClientWayland"), Cxx: true},
	{Name: "NucleusWindowClientPasteboard", Kind: Library, Path: "window-client/Sources/NucleusWindowClientPasteboard", Imports: Imports("NucleusWindowClientWayland", "NucleusWindowClientRuntime", "WaylandClientDispatch", "WaylandProtocolTypes", "NucleusUI"), Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "NucleusWindowClientInput", Kind: Library, Path: "window-client/Sources/NucleusWindowClientInput", Imports: Imports("NucleusWindowClientWayland", "WaylandClientDispatch", "WaylandProtocolTypes", "NucleusUI", "NucleusAppHostProtocols", "NucleusTypes"), Cxx: true},
	{Name: "NucleusLinuxHost", Kind: Library, Path: "window-client/Sources/NucleusLinuxHost", Imports: Imports("NucleusApp", "NucleusAppHostProtocols", "NucleusDiagnostics", "NucleusLayers", "NucleusLinuxReactor", "NucleusRenderHost", "NucleusRenderModel", "NucleusUI", "NucleusWindowClientContracts", "NucleusWindowClientHost", "NucleusWindowClientInput", "NucleusWindowClientPasteboard", "NucleusWindowClientProcessC", "NucleusWindowClientRender", "NucleusWindowClientRuntime", "NucleusWindowClientWayland", "WaylandClientDispatch"), Cxx: true},
	{Name: "NucleusDesktop", Kind: Library, Public: true, Path: "desktop/Sources/NucleusDesktop", Imports: Imports("Nucleus", "NucleusAppHostProtocols", "NucleusWindowClientContracts", "NucleusWindowClientHost"), Cxx: true},
	{Name: "NucleusDesktopTests", Kind: TestSuite, Path: "desktop/Tests/NucleusDesktopTests", Imports: Imports("NucleusDesktop"), Cxx: true, Platforms: []Platform{Linux}},
	{Name: "NucleusWindowClientWaylandTests", Kind: TestSuite, Path: "window-client/Tests/NucleusWindowClientWaylandTests", Imports: Imports("NucleusGeometry", "NucleusAppHostProtocols", "NucleusTypes", "NucleusWindowClientWayland"), Cxx: true, Platforms: []Platform{Linux}},
	{Name: "NucleusWindowClientRenderTests", Kind: TestSuite, Path: "window-client/Tests/NucleusWindowClientRenderTests", Imports: Imports("NucleusWindowClientRender"), Cxx: true, Platforms: []Platform{Linux}},
}
