package catalog

import (
	"fmt"
	"slices"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/docc"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/release"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkresolve"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// A Platform is one platform the SDK supports.
type Platform struct {
	// Name is what a delivery calls it, and Title what a version does: the
	// platform its record gives each download.
	Name, Title string
	// Target is what its checks verify, whose role runs its candidate.
	Target string
	// Package is the task that assembles its complete SDK package: what a
	// version carries for it, and nothing of another platform's.
	Package string
}

// Platforms are what a version of the SDK carries, in the order it lists
// them. This is the only list of them: protected main qualifies each one's
// package, and a delivery joins them.
var Platforms = []Platform{
	{Name: "macos", Title: "macOS", Target: MacOSTarget, Package: "sdk.package.macos"},
	{Name: "linux", Title: "Linux", Target: LinuxTarget, Package: "sdk.package.linux"},
	{Name: "windows", Title: "Windows", Target: WindowsTarget, Package: "sdk.package.windows"},
	{Name: "android", Title: "Android", Target: AndroidTarget, Package: "sdk.package.android"},
	{Name: "web", Title: "Web", Target: WebTarget, Package: "sdk.package.web"},
}

// Installed reports whether the Bitmeadow CLI installs the platform's SDK.
// SwiftPM builds for the others, whose packages hold modules.
func (platform Platform) Installed() bool {
	return platform.Target == AndroidTarget || platform.Target == WebTarget
}

// Witness is the file a version's tree holds when it carries the platform:
// the descriptor of its download, or the interfaces measured of its build.
func (platform Platform) Witness() string {
	if platform.Installed() {
		return "Bitmeadow" + platform.Title + ".json"
	}
	return "abi/" + release.ContractFile(platform.Target, "api")
}

// SDKRelease joins the packages a delivery selects with their
// documentation. A version of the public SDK repository exposes it. No job
// that builds or tests a platform runs it, so no platform waits for another:
// CI joins the packages of a push once its verdict is known.
const SDKRelease = "sdk.release"

// SDKResolution resolves SDKRelease as an application does. No release is
// kept or published without it. It reads every platform's package, so it is
// no test lane, which a change to one platform would select.
const SDKResolution = "sdk.resolution"

// Releases are what protected main qualifies: each platform's package. Each
// qualifies on the checks of its target and the shared ones, whatever
// becomes of another's. A run reproduces what a release reads before it
// qualifies.
var Releases = packages()

// Without divides the platforms into those a version carries and those it
// leaves out, which are named. Linux is in every version: the Bitmeadow CLI
// installs the Android and Web SDKs there, and it renders the documentation.
func Without(names []string) (carried, left []Platform, err error) {
	for index, name := range names {
		switch {
		case !slices.ContainsFunc(Platforms, func(platform Platform) bool { return platform.Name == name }):
			return nil, nil, fmt.Errorf("the SDK supports no platform %q", name)
		case name == "linux":
			return nil, nil, fmt.Errorf("every version carries Linux")
		case slices.Contains(names[:index], name):
			return nil, nil, fmt.Errorf("%s is left out twice", name)
		}
	}
	for _, platform := range Platforms {
		if slices.Contains(names, platform.Name) {
			left = append(left, platform)
		} else {
			carried = append(carried, platform)
		}
	}
	return carried, left, nil
}

// Assembly are the tasks that make the release of the carried platforms:
// their documentation, SDKRelease and SDKResolution. omitted says why the
// version leaves each other platform out.
func Assembly(carried []Platform, omitted []sdkformat.Omission) []task.Task {
	var members, documented []string
	var all, desktop task.Scope
	for _, platform := range carried {
		members, all.Targets = append(members, platform.Package), append(all.Targets, platform.Target)
		if !platform.Installed() {
			documented, desktop.Targets = append(documented, platform.Package), append(desktop.Targets, platform.Target)
		}
	}
	docs := docc.Site("sdk.docs", documented)
	joined := release.Unified(SDKRelease, members, docs.Name, omitted)
	joined.Role = role.Linux
	check := sdkresolve.Joined(SDKResolution, SDKRelease)
	docs.Scope, joined.Scope, check.Scope = desktop, all, all
	return []task.Task{docs, joined, check}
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
// assembly runs.
func platformScope(name string) (task.Scope, bool) {
	for _, platform := range Platforms {
		if platform.Package == name {
			return task.Scope{Targets: []string{platform.Target}}, true
		}
	}
	return task.Scope{}, false
}
