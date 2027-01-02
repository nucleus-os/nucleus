package framework

import "path/filepath"

// HermesUnit is the shared library that holds Hermes once for every module
// that uses it.
const HermesUnit = "BitmeadowHermes"

// hermesArchive is the Hermes tree's library, which holds the VM and JSI.
const hermesArchive = "libBitmeadowHermes.a"

// hermesInclude is the Hermes tree's header directory.
const hermesInclude = "include"

// hermesLink links the Hermes unit, or a program that holds its members,
// against the tree's archive in lib and the system libraries Hermes uses.
// The archive loads whole, so whatever Hermes symbol a client of the unit
// reaches, the unit defines it once. Hermes loads ICU when a runtime starts
// and links none.
func hermesLink(platform Platform, lib string) []string {
	archive := filepath.Join(lib, hermesArchive)
	if platform == MacOS {
		return []string{
			"-Xlinker", "-force_load", "-Xlinker", archive,
			"-framework", "Foundation", "-framework", "CoreFoundation",
		}
	}
	return []string{
		"-Xlinker", "--whole-archive", archive, "-Xlinker", "--no-whole-archive",
		"-ldl", "-lpthread", "-latomic",
	}
}
