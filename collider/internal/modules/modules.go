// Package modules declares what Bitmeadow is made of: its modules, the
// third-party packages and modules it imports, and the libraries it ships.
//
// It holds declarations and nothing that runs a build. No recipe imports
// it, so a declaration is no part of any recipe's identity: the planner
// resolves the declarations into each task's canonical inputs, and a task's
// key changes exactly when what the task reads of them does.
package modules

import (
	"slices"

	. "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
)

// Products are the libraries Bitmeadow ships, the roots every platform builds
// beside its tests and executables.
var Products = []Import{
	Only("Bitmeadow", Linux, MacOS, Android, Windows), Only("BitmeadowGPU", Linux, MacOS, Android, Windows), Only("BitmeadowFoundation", Linux, MacOS, Android, Windows),
	Only("BitmeadowGPUView", Linux, MacOS, Android, Windows), Only("BitmeadowDesktop", Linux), Only("BitmeadowSessionProtocol", Linux),
}

// Declared is everything declared: Bitmeadow's modules after the third-party
// modules they import.
func Declared() Declarations {
	return Declarations{
		Modules:  slices.Concat(ThirdParty, nitroFixtures, Bitmeadow),
		Products: slices.Clone(Products),
		Packages: slices.Clone(Packages),
	}
}
