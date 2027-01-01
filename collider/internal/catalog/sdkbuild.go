package catalog

import "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

// sdkConfiguration compiles what the published SDK holds, with one policy
// on every role. It stays apart from the development and deployed
// configurations, so editing it rekeys neither. The SDK's archives hold the
// objects. Nothing loads a library.
var sdkConfiguration = framework.Configuration{
	Name: "sdk", Group: "tests",
	Swift: []string{"-O"}, C: []string{"-Os"},
	DisableTesting:      true,
	PrivateNames:        true,
	PackageOptimization: framework.PackageOptimization,
	Static:              true,
}
