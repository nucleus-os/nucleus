package sdk

import (
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/modules"
)

func declared(t *testing.T) framework.Graph {
	t.Helper()
	graph, err := framework.NewGraph(modules.Declared())
	if err != nil {
		t.Fatal(err)
	}
	return graph
}

func TestEachPlatformRendersItsSection(t *testing.T) {
	graph := declared(t)
	for _, platform := range []Platform{MacOS, Linux} {
		section, err := Section(graph, platform.Platform, platform.LocalBinary())
		if err != nil {
			t.Fatalf("%s: %v", platform.Name, err)
		}
		for _, product := range Products(graph, platform.Platform) {
			if !strings.Contains(section, `.target(name: "`+product+`"`) {
				t.Errorf("%s section declares no %s target", platform.Name, product)
			}
		}
		// The Linux client no longer drags in theme asset I/O. Neither
		// SDK slice should require its collections package.
		if strings.Contains(section, `.package(url: "https://github.com/apple/swift-collections.git", exact:`) {
			t.Errorf("%s SDK unexpectedly requires swift-collections", platform.Name)
		}
	}
}

// SwiftPM lets a versioned package, as consumers take the SDK, depend only
// on versions, so a pinned remote package is required at its release.
func TestRemotePackagesAreRequiredAtTheirRelease(t *testing.T) {
	for _, pkg := range modules.Packages {
		got := dependency(pkg)
		if pkg.Local != "" {
			continue
		}
		if pkg.Version == "" || got != `.package(url: "`+pkg.URL+`", exact: "`+pkg.Version+`")` {
			t.Errorf("%s is required as %s", pkg.Name, got)
		}
	}
}

// A system library names its pkg-config package, so SwiftPM finds headers
// outside the default search path, as libdrm's drm.h is.
func TestLinuxSystemLibrariesNameTheirPkgConfigPackage(t *testing.T) {
	graph := declared(t)
	section, err := Section(graph, Linux.Platform, Linux.LocalBinary())
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(section, `.systemLibrary(name: "GbmC", pkgConfig: "gbm")`) {
		t.Errorf("the Linux section lacks the GBM dependency:\n%s", section)
	}
	if !strings.Contains(section, `.systemLibrary(name: "DrmC", pkgConfig: "libdrm")`) {
		t.Errorf("the Linux section declares libdrm without its pkg-config package:\n%s", section)
	}
}
