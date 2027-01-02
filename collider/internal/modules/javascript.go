package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var javascriptModules = []Module{
	// One Hermes runtime with Nitro installed and its event loop: the C++
	// that holds the runtime, and the Swift that owns and drives it.
	{
		Name: "JavaScriptExecutionCxx", Domain: "javascript", Kind: CLibrary, Hermes: true,
		Path:    "frameworks/javascript/Sources/JavaScriptExecutionCxx",
		Imports: Imports("NitroModulesCxx"),
		Targets: []Platform{MacOS, Linux},
	},
	{
		Name: "JavaScriptExecution", Domain: "javascript", Kind: Library, Cxx: true,
		Path:    "frameworks/javascript/Sources/JavaScriptExecution",
		Imports: Imports("JavaScriptExecutionCxx"),
		Targets: []Platform{MacOS, Linux},
	},
	// The main actor's runtime belongs to the main thread, so the suites that
	// create one run under the Linux main run loop, as a host does.
	{
		Name: "JavaScriptRuntimeTests", Domain: "validation", Kind: TestSuite, Cxx: true, SuppliesEntry: true,
		Path:      "frameworks/javascript/Tests/JavaScriptRuntimeTests",
		Imports:   append(Imports("JavaScriptExecution"), Only("LinuxReactor", Linux)),
		Platforms: []Platform{MacOS, Linux},
	},
	{
		Name: "NitroRuntimeTestSupport", Domain: "validation", Kind: CLibrary, Hermes: true,
		Path:    "frameworks/javascript/Tests/Support/NitroRuntimeTestSupport",
		Imports: Imports("NitroModulesCxx"),
	},
	{
		Name: "NitroRuntimeTests", Domain: "validation", Kind: TestSuite, Cxx: true,
		Path:      "frameworks/javascript/Tests/NitroRuntimeTests",
		Imports:   Imports("NitroModules", "NitroRuntimeTestSupport"),
		Platforms: []Platform{MacOS, Linux},
	},
	{
		Name: "NitroUpstreamTestSupport", Domain: "validation", Kind: CLibrary, Hermes: true,
		Path: "frameworks/javascript/Tests/Support/NitroUpstreamTestSupport",
		Imports: Imports(
			"JavaScriptExecutionCxx", "NitroTestSwiftBridge", "NitroTestExternalSwiftBridge", "NitroModulesCxx",
		),
	},
	// Upstream's standalone suite, from the bundle its lane names, in the
	// main actor's runtime.
	{
		Name: "NitroUpstreamTests", Domain: "validation", Kind: TestSuite, Cxx: true, SuppliesEntry: true,
		Path:      "frameworks/javascript/Tests/NitroUpstreamTests",
		Imports:   append(Imports("JavaScriptExecution", "NitroUpstreamTestSupport"), Only("LinuxReactor", Linux)),
		Platforms: []Platform{MacOS, Linux},
	},
}
