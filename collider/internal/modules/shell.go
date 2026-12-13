package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var shellModules = []Module{
	{Name: "NucleusShellPamC", Kind: SystemLibrary, Path: "shell/Sources/NucleusShellPamC", PkgConfig: "pam"},
	{Name: "NucleusShellAuthWire", Kind: Library, Path: "shell/auth-wire/Sources/NucleusShellAuthWire"},
	{Name: "NucleusShellPamHelper", Kind: Executable, Path: "shell/Sources/NucleusShellPamHelper", Imports: Imports("NucleusShellAuthWire", "NucleusShellPamC"), Platforms: []Platform{Linux}},
	{Name: "NucleusShellThreadSanitizerHarness", Kind: Executable, Path: "shell/SanitizerHarnesses/NucleusShellThreadSanitizerHarness", Imports: Imports("NucleusWindowClientHost"), Cxx: true, Platforms: []Platform{Linux}},
	{Name: "NucleusShellProduct", Kind: Library, Path: "shell/shell-kit/Sources/NucleusShellProduct", Imports: Imports("NucleusUI"), Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "NucleusShellProcessC", Kind: CLibrary, Path: "shell/shell-kit/Sources/NucleusShellProcessC"},
	{Name: "NucleusShellAuth", Kind: Library, Path: "shell/shell-kit/Sources/NucleusShellAuth", Imports: Imports("NucleusShellAuthWire", "NucleusShellProcessC", "NucleusShellProduct", "NucleusUI"), Cxx: true},
	{Name: "NucleusShellServices", Kind: Library, Path: "shell/shell-kit/Sources/NucleusShellServices", Imports: Imports("NucleusSynchronization", "NucleusFoundation", "NucleusLinuxDBus", "NucleusControlClient", "NucleusControlProtocol", "NucleusThemeAssetIO", "NucleusUI", "NucleusConfig", "NucleusSessionProtocol"), Cxx: true},
	{Name: "NucleusShellRuntime", Kind: Library, Path: "shell/shell-kit/Sources/NucleusShellRuntime", Imports: Imports("NucleusAppHostProtocols", "NucleusWindowClientContracts", "NucleusWindowClientRuntime", "NucleusWindowClientWayland", "NucleusWindowClientPasteboard", "NucleusWindowClientRender", "NucleusWindowClientInput", "NucleusWindowClientHost", "NucleusWindowClientProcessC", "NucleusShellProduct", "NucleusShellAuth", "NucleusShellServices", "NucleusLinuxReactor", "NucleusLinuxDBus", "NucleusLinuxAccessibility", "NucleusLinuxEnvironment", "NucleusSessionProtocol", "NucleusConfig", "NucleusAppHostBundle", "NucleusLayers", "NucleusRenderHost", "NucleusRenderModel", "NucleusRenderer", "NucleusTextBackend", "NucleusUI", "NucleusUIEmbedder", "Tracy", "WaylandClientDispatch", "NucleusDiagnostics", "WaylandClient"), Cxx: true},
	{Name: "NucleusShell", Kind: Executable, Path: "shell/Sources/NucleusShell", Imports: Imports("NucleusShellRuntime", "NucleusLinuxReactor"), Cxx: true, Platforms: []Platform{Linux}},
	{Name: "NucleusShellAuthWireTests", Kind: TestSuite, Path: "shell/auth-wire/Tests/NucleusShellInputTests", Imports: Imports("NucleusShellAuthWire", "NucleusShellPamHelper"), Platforms: []Platform{Linux}},
	{Name: "NucleusShellPamAttemptFixture", Kind: Executable, Path: "shell/shell-kit/Tests/Fixtures/NucleusShellPamAttemptFixture", Platforms: []Platform{Linux}},
	{Name: "NucleusWindowClientRuntimeTests", Kind: TestSuite, Path: "shell/shell-kit/Tests/NucleusShellLoopTests", Imports: Imports("NucleusWindowClientRuntime", "NucleusWindowClientProcessC"), Cxx: true, Platforms: []Platform{Linux}},
	{Name: "NucleusShellServicesTests", Kind: TestSuite, Path: "shell/shell-kit/Tests/NucleusShellServicesTests", Imports: Imports("NucleusShellServices", "NucleusConfig", "NucleusSessionProtocol", "NucleusUI", "NucleusLinuxDBus"), Cxx: true, Platforms: []Platform{Linux}},
	{Name: "NucleusShellAuthTests", Kind: TestSuite, Path: "shell/shell-kit/Tests/NucleusShellAuthTests", Imports: Imports("NucleusShellAuth", "NucleusShellAuthWire", "NucleusShellProcessC", "NucleusShellPamAttemptFixture", "NucleusUI", "NucleusShellProduct"), Cxx: true, Platforms: []Platform{Linux}},
	{Name: "NucleusShellProductTests", Kind: TestSuite, Path: "shell/shell-kit/Tests/NucleusShellProductTests", Imports: Imports("NucleusShellProduct", "NucleusUI", "NucleusUIEmbedder", "NucleusUITestSupport", "NucleusTypes"), Cxx: true, Platforms: []Platform{Linux}},
}
