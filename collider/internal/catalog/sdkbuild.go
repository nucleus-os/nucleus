package catalog

import (
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// sdkConfiguration compiles what the published SDK holds, with one policy
// on every role. It stays apart from the development and deployed
// configurations, so editing it rekeys neither.
func sdkConfiguration(owner string) framework.Configuration {
	c := framework.Configuration{
		Name: "sdk", Group: "tests",
		Swift: []string{"-O"}, C: []string{"-Os"},
		DisableTesting:      true,
		PrivateNames:        true,
		PackageOptimization: framework.PackageOptimization,
	}
	if owner == role.Linux {
		// The SDK's archive holds the objects. Nothing loads a library.
		c.Static = true
		return c
	}
	// The macOS SDK still ships each unit as a dynamic framework.
	c.Layout = func(unit string) framework.LibraryLayout {
		return framework.LibraryLayout{
			InstallName: "@rpath/" + unit + ".framework/" + unit,
			Runpath:     "@loader_path/..",
			Symbols:     unit + ".framework.dSYM",
		}
	}
	return c
}
