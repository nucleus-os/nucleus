package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var javascriptModules = []Module{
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
			"NitroTestRunner", "NitroTestSwiftBridge", "NitroTestExternalSwiftBridge", "NitroModulesCxx",
		),
	},
	// Upstream's standalone suite, from the bundle its lane names.
	{
		Name: "NitroUpstreamTests", Domain: "validation", Kind: TestSuite,
		Path:      "frameworks/javascript/Tests/NitroUpstreamTests",
		Imports:   Imports("NitroUpstreamTestSupport"),
		Platforms: []Platform{MacOS, Linux},
	},
}
