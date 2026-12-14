package modules

import "slices"

// Nucleus groups the first-party declarations by owner. NewGraph derives
// build order independently of the order of these groups.
var Nucleus = slices.Concat(
	foundationModules, frameworkModules, bindingsModules, coreModules, engineModules,
	linuxModules, sessionModules, waylandModules, windowModules,
	compositorModules, shellModules, integrationModules,
)
