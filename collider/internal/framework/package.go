package framework

// Package is a third-party Swift package pinned to one release. Its modules
// build as frameworks like Nucleus's, from that release's sources, without
// library evolution: no client outlives the pin.
type Package struct {
	Name, URL string
	// Version is the release tag a manifest requires exactly: SwiftPM lets a
	// versioned package, such as the published SDK, depend only on
	// versions. Revision is that tag's commit, which fetching checks.
	Version, Revision string
	// Local is the checkout of a package the repository carries as a
	// submodule, which SwiftPM reads by path; it has no URL or revision.
	Local string
}

// Declarations are what the checkout declares Nucleus is made of. The
// packages that build hold none: the planner resolves these into each
// task's inputs, so a declaration reaches exactly the tasks that read it.
type Declarations struct {
	// Modules are every module, each after the modules it imports.
	Modules []Module
	// Products are the libraries Nucleus ships, the roots every platform
	// builds beside its tests and executables.
	Products []Import
	// Packages are the third-party packages modules come from.
	Packages []Package
}
