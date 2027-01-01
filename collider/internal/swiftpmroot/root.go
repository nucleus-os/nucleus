// Package swiftpmroot is the root an application's SwiftPM runs in. It is
// apart from linuxroot because every Linux recipe keys on that package, and
// nothing the SDK is built from reads this.
package swiftpmroot

import "github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"

// Unzip is the tree of the program SwiftPM starts to unpack a binary target.
const Unzip = "environment.unzip"

// Environment is what an action sees that resolves or builds a package as an
// application's build does: the toolchain and the linker compile its
// manifest, Git reads its dependencies and unzip unpacks their binaries.
var Environment = linuxroot.Environment{
	Layers: []string{linuxroot.Runtime, linuxroot.Compiler, linuxroot.Tools, Unzip},
	Mounts: []linuxroot.Mount{{Tree: linuxroot.Swift, Target: linuxroot.SwiftRoot}},
}
