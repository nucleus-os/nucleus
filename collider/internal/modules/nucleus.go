package modules

import "slices"

// Nucleus groups the first-party declarations by the directory that owns
// each module. NewGraph orders modules by the graph alone, so neither the
// order of these groups nor a module's place in one reaches any task.
var Nucleus = slices.Concat(
	foundationModules, frameworkModules, gpuModules, bindingsModules, waylandModules,
	backendModules, linuxModules, windowModules, macosModules, androidModules,
	sdkModules, sessionModules, compositorModules, shellModules, integrationModules,
)
