package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var shellModules = []Module{
	{Name: "ShellPamC", Domain: "platform", Kind: SystemLibrary, Path: "desktop/shell/Sources/ShellPamC", PkgConfig: "pam"},
	{Name: "ShellAuthWire", Domain: "shell", Kind: Library, Path: "desktop/shell/Sources/ShellAuthWire"},
	{Name: "BitmeadowShellPamHelper", Domain: "assembly", Kind: Executable, Path: "desktop/shell/Sources/BitmeadowShellPamHelper", Imports: Imports("ShellAuthWire", "ShellPamC"), Platforms: []Platform{Linux}, Targets: []Platform{Linux}},
	{Name: "ShellThreadSanitizerHarness", Domain: "validation", Kind: Executable, Path: "desktop/shell/SanitizerHarnesses/ShellThreadSanitizerHarness", Imports: Imports("BitmeadowWindowClientHost"), Cxx: true, Platforms: []Platform{Linux}},
	{Name: "ShellProduct", Domain: "shell-ui", Kind: Library, Path: "desktop/shell/Sources/ShellProduct", Imports: Imports("BitmeadowUI"), Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "ShellProcessC", Domain: "platform", Kind: CLibrary, Path: "desktop/shell/Sources/ShellProcessC"},
	{Name: "ShellAuth", Domain: "shell", Kind: Library, Path: "desktop/shell/Sources/ShellAuth", Imports: Imports("ShellAuthWire", "ShellProcessC", "ShellProduct", "BitmeadowTextEditing"), Cxx: true},
	{Name: "ShellServices", Domain: "service-client", Kind: Library, Path: "desktop/shell/Sources/ShellServices", Imports: Imports("BitmeadowSynchronization", "LinuxReactor", "LinuxDBus", "DesktopControlClient", "ControlProtocol", "ThemeAssetIO", "BitmeadowConfig", "BitmeadowSessionMessages", "BitmeadowDiagnostics")},
	{Name: "ShellRuntime", Domain: "assembly", Kind: Library, Path: "desktop/shell/Sources/ShellRuntime", Imports: Imports("BitmeadowWindowClientContracts", "WindowClientRuntime", "BitmeadowWindowClientWayland", "WindowClientPasteboard", "WindowClientRender", "WindowClientInput", "BitmeadowWindowClientHost", "WindowClientProcessC", "ShellProduct", "ShellAuth", "ShellServices", "LinuxReactor", "LinuxAccessibility", "LinuxEnvironment", "BitmeadowSessionProtocol", "BitmeadowConfig", "AppHostBundle", "Layers", "RenderHost", "RenderModel", "Renderer", "TextBackend", "BitmeadowUI", "UIEmbedder", "Tracy", "WaylandClientDispatch", "BitmeadowDiagnostics"), Cxx: true},
	{Name: "BitmeadowShell", Domain: "assembly", Kind: Executable, Path: "desktop/shell/Sources/BitmeadowShell", Imports: Imports("ShellRuntime", "LinuxReactor"), Cxx: true, Platforms: []Platform{Linux}, Targets: []Platform{Linux}},
	{Name: "ShellAuthWireTests", Domain: "validation", Kind: TestSuite, Path: "desktop/shell/Tests/ShellAuthWireTests", Imports: Imports("ShellAuthWire", "BitmeadowShellPamHelper"), Platforms: []Platform{Linux}},
	{Name: "ShellPamAttemptFixture", Domain: "validation", Kind: Executable, Path: "desktop/shell/Tests/Fixtures/ShellPamAttemptFixture", Platforms: []Platform{Linux}},
	{Name: "WindowClientRuntimeTests", Domain: "validation", Kind: TestSuite, Path: "desktop/shell/Tests/WindowClientRuntimeTests", Imports: Imports("WindowClientRuntime", "WindowClientProcessC"), Cxx: true, Platforms: []Platform{Linux}},
	{Name: "ShellServicesTests", Domain: "validation", Kind: TestSuite, Path: "desktop/shell/Tests/ShellServicesTests", Imports: Imports("ShellServices", "BitmeadowConfig", "BitmeadowSessionMessages", "LinuxDBus", "LinuxDBusTestSupport"), Platforms: []Platform{Linux}},
	{Name: "ShellAuthTests", Domain: "validation", Kind: TestSuite, Path: "desktop/shell/Tests/ShellAuthTests", Imports: Imports("ShellAuth", "ShellAuthWire", "ShellProcessC", "ShellPamAttemptFixture", "BitmeadowTextEditing", "ShellProduct"), Cxx: true, Platforms: []Platform{Linux}},
	{Name: "ShellProductTests", Domain: "validation", Kind: TestSuite, Path: "desktop/shell/Tests/ShellProductTests", Imports: Imports("ShellProduct", "BitmeadowUI", "UIEmbedder", "UITestSupport", "BitmeadowGraphics"), Cxx: true, Platforms: []Platform{Linux}},
}
