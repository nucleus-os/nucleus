// Package modules declares what Nucleus is made of: its modules, the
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

// Products are the libraries Nucleus ships, the roots every platform builds
// beside its tests and executables.
var Products = []Import{
	Only("Nucleus", Linux, MacOS, Android, Windows), Only("NucleusGPU", Linux, MacOS, Android, Windows), Only("NucleusFoundation", Linux, MacOS, Android, Windows),
	Only("NucleusGPUView", Linux, MacOS, Android, Windows), Only("NucleusDesktop", Linux), Only("NucleusSessionProtocol", Linux),
}

// Declared is everything declared: Nucleus's modules after the third-party
// modules they import.
func Declared() Declarations {
	return Declarations{
		Modules:  append(slices.Clone(ThirdParty), Nucleus...),
		Products: slices.Clone(Products),
		Packages: slices.Clone(Packages),
	}
}
