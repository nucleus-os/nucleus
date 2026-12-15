package catalog

import "github.com/nucleus-os/nucleus/collider/internal/framework"

// Resolve SDK policy into the actual compile and link arguments. Editing
// this declaration must not rekey a development build or another role.
func appleShipping() framework.Configuration {
	return framework.Configuration{
		Name: "shipping", Group: "tests",
		Swift: []string{"-O"}, C: []string{"-Os"},
		DisableTesting:      true,
		PackageOptimization: []string{"-allow-non-resilient-access", "-package-cmo"},
		Layout: func(unit string) framework.LibraryLayout {
			return framework.LibraryLayout{
				InstallName: "@rpath/" + unit + ".framework/" + unit,
				Runpath:     "@loader_path/..",
				Symbols:     unit + ".framework.dSYM",
			}
		},
	}
}
