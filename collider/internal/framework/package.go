package framework

// Package is a third-party Swift package pinned to one release. Its modules
// build as frameworks like Bitmeadow's, from that release's sources, without
// library evolution: no client outlives the pin.
type Package struct {
	Name, URL string
	// Version is the release tag a manifest requires exactly: SwiftPM lets a
	// versioned package, such as the published SDK, depend only on
	// versions. Revision is that tag's commit, which fetching checks.
	Version, Revision string
	// Local is the checkout of a package the repository carries as a
	// submodule, which SwiftPM reads by path. Its revision is the one the
	// gitlink records. With a URL, host builds compile its modules from that
	// commit of the remote; without one no host build compiles them.
	Local string
	// Submodules are the package's own submodules its sources read, by
	// path. Its tree holds each at the commit the package pins.
	Submodules []string
}

// Builds reports whether host builds compile the package's modules from a
// tree of its pinned sources.
func (pkg Package) Builds() bool { return pkg.URL != "" }

// Declarations are what the checkout declares Bitmeadow is made of. The
// packages that build hold none: the planner resolves these into each
// task's inputs, so a declaration reaches exactly the tasks that read it.
type Declarations struct {
	// NewGraph orders Modules after their dependencies.
	Modules []Module
	// Products are the libraries Bitmeadow ships, the roots every platform
	// builds beside its tests and executables.
	Products []Import
	// Packages are the third-party packages modules come from.
	Packages []Package
}
