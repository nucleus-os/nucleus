package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var shellModules = []Module{
	{Name: "ShellPamC", Domain: "platform", Kind: SystemLibrary, Path: "shell/Sources/ShellPamC", PkgConfig: "pam"},
	{Name: "ShellAuthWire", Domain: "shell", Kind: Library, Path: "shell/auth-wire/Sources/ShellAuthWire"},
	{Name: "NucleusShellPamHelper", Domain: "assembly", Kind: Executable, Path: "shell/Sources/NucleusShellPamHelper", Imports: Imports("ShellAuthWire", "ShellPamC"), Platforms: []Platform{Linux}, Targets: []Platform{Linux}},
	{Name: "ShellThreadSanitizerHarness", Domain: "validation", Kind: Executable, Path: "shell/SanitizerHarnesses/ShellThreadSanitizerHarness", Imports: Imports("NucleusWindowClientHost"), Cxx: true, Platforms: []Platform{Linux}},
	{Name: "ShellProduct", Domain: "shell-ui", Kind: Library, Path: "shell/shell-kit/Sources/ShellProduct", Imports: Imports("NucleusUI"), Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "ShellProcessC", Domain: "platform", Kind: CLibrary, Path: "shell/shell-kit/Sources/ShellProcessC"},
	{Name: "ShellAuth", Domain: "shell", Kind: Library, Path: "shell/shell-kit/Sources/ShellAuth", Imports: Imports("ShellAuthWire", "ShellProcessC", "ShellProduct", "NucleusTextEditing"), Cxx: true},
	{Name: "ShellServices", Domain: "service-client", Kind: Library, Path: "shell/shell-kit/Sources/ShellServices", Imports: Imports("NucleusSynchronization", "LinuxReactor", "LinuxDBus", "DesktopControlClient", "ControlProtocol", "ThemeAssetIO", "NucleusConfig", "NucleusSessionMessages", "NucleusDiagnostics")},
	{Name: "ShellRuntime", Domain: "assembly", Kind: Library, Path: "shell/shell-kit/Sources/ShellRuntime", Imports: Imports("NucleusWindowClientContracts", "WindowClientRuntime", "NucleusWindowClientWayland", "WindowClientPasteboard", "WindowClientRender", "WindowClientInput", "NucleusWindowClientHost", "WindowClientProcessC", "ShellProduct", "ShellAuth", "ShellServices", "LinuxReactor", "LinuxAccessibility", "LinuxEnvironment", "NucleusSessionProtocol", "NucleusConfig", "AppHostBundle", "Layers", "RenderHost", "RenderModel", "Renderer", "TextBackend", "NucleusUI", "UIEmbedder", "Tracy", "WaylandClientDispatch", "NucleusDiagnostics", "WaylandClient"), Cxx: true},
	{Name: "NucleusShell", Domain: "assembly", Kind: Executable, Path: "shell/Sources/NucleusShell", Imports: Imports("ShellRuntime", "LinuxReactor"), Cxx: true, Platforms: []Platform{Linux}, Targets: []Platform{Linux}},
	{Name: "ShellAuthWireTests", Domain: "validation", Kind: TestSuite, Path: "shell/auth-wire/Tests/ShellAuthWireTests", Imports: Imports("ShellAuthWire", "NucleusShellPamHelper"), Platforms: []Platform{Linux}},
	{Name: "ShellPamAttemptFixture", Domain: "validation", Kind: Executable, Path: "shell/shell-kit/Tests/Fixtures/ShellPamAttemptFixture", Platforms: []Platform{Linux}},
	{Name: "WindowClientRuntimeTests", Domain: "validation", Kind: TestSuite, Path: "shell/shell-kit/Tests/WindowClientRuntimeTests", Imports: Imports("WindowClientRuntime", "WindowClientProcessC"), Cxx: true, Platforms: []Platform{Linux}},
	{Name: "ShellServicesTests", Domain: "validation", Kind: TestSuite, Path: "shell/shell-kit/Tests/ShellServicesTests", Imports: Imports("ShellServices", "NucleusConfig", "NucleusSessionMessages", "LinuxDBus"), Platforms: []Platform{Linux}},
	{Name: "ShellAuthTests", Domain: "validation", Kind: TestSuite, Path: "shell/shell-kit/Tests/ShellAuthTests", Imports: Imports("ShellAuth", "ShellAuthWire", "ShellProcessC", "ShellPamAttemptFixture", "NucleusTextEditing", "ShellProduct"), Cxx: true, Platforms: []Platform{Linux}},
	{Name: "ShellProductTests", Domain: "validation", Kind: TestSuite, Path: "shell/shell-kit/Tests/ShellProductTests", Imports: Imports("ShellProduct", "NucleusUI", "UIEmbedder", "UITestSupport", "NucleusGraphics"), Cxx: true, Platforms: []Platform{Linux}},
}
