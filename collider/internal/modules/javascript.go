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
}
