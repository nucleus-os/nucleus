package catalog

import "github.com/nucleus-os/nucleus/collider/internal/task"

// A Platform is one platform the SDK supports.
type Platform struct {
	// Target is what its checks verify, whose role runs its candidate.
	Target string
	// Package is the task that assembles its complete SDK package: what a
	// version carries for it, and nothing of another platform's.
	Package string
}

// Platforms are what a version of the SDK carries, in the order it lists
// them. This is the only list of them: the release joins these packages, is
// for these targets, and records each download's platform for the steps
// that publish it.
var Platforms = []Platform{
	{Target: MacOSTarget, Package: "sdk.package.macos"},
	{Target: LinuxTarget, Package: "sdk.package.linux"},
	{Target: WindowsTarget, Package: "sdk.package.windows"},
	{Target: AndroidTarget, Package: "sdk.package.android"},
	{Target: WebTarget, Package: "sdk.package.web"},
}

// SDKRelease is the release a version of the public SDK repository exposes:
// every platform's package joined with the documentation.
const SDKRelease = "sdk.release"

// Releases are the tasks whose outputs protected main publishes beyond the
// product store. Each qualifies on the checks of the targets of its scope
// and the shared ones. The SDK is for every platform, so a version follows
// only from a revision that passes on all of them. A run reproduces what a
// release reads before it publishes any.
var Releases = []string{SDKRelease}

// SDKTargets are the targets a version of the SDK is for.
func SDKTargets() []string {
	targets := make([]string, 0, len(Platforms))
	for _, platform := range Platforms {
		targets = append(targets, platform.Target)
	}
	return targets
}

// packages are the tasks that assemble the platforms' packages.
func packages() []string {
	names := make([]string, 0, len(Platforms))
	for _, platform := range Platforms {
		names = append(names, platform.Package)
	}
	return names
}

// packageOf is the task that assembles target's package.
func packageOf(target string) string {
	for _, platform := range Platforms {
		if platform.Target == target {
			return platform.Package
		}
	}
	panic("the SDK does not support " + target)
}

// platformScope is the scope of a platform's package, wherever its portable
// assembly runs, and of the release that joins them all.
func platformScope(name string) (task.Scope, bool) {
	if name == SDKRelease {
		return task.Scope{Targets: SDKTargets()}, true
	}
	for _, platform := range Platforms {
		if platform.Package == name {
			return task.Scope{Targets: []string{platform.Target}}, true
		}
	}
	return task.Scope{}, false
}
