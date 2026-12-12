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
		section, err := Section(graph, platform.Platform, platform.localBinary())
		if err != nil {
			t.Fatalf("%s: %v", platform.Name, err)
		}
		for _, product := range Products {
			if !strings.Contains(section, `.target(name: "`+product+`"`) {
				t.Errorf("%s section declares no %s target", platform.Name, product)
			}
		}
		// Linux's host reaches swift-collections; macOS's reaches no
		// third-party package.
		depends := strings.Contains(section, `.package(url: "https://github.com/apple/swift-collections.git", exact:`)
		if depends != (platform == Linux) {
			t.Errorf("%s section's dependencies:\n%s", platform.Name, section)
		}
	}
}

// SwiftPM lets a versioned package, as consumers take the SDK, depend only
// on versions, so a pinned remote package is required at its release.
func TestRemotePackagesAreRequiredAtTheirRelease(t *testing.T) {
	for _, pkg := range modules.Packages {
		got := dependency(pkg, "/workspace")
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
	section, err := Section(graph, Linux.Platform, Linux.localBinary())
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(section, `.systemLibrary(name: "NucleusDrmC", pkgConfig: "libdrm")`) {
		t.Errorf("the Linux section declares libdrm without its pkg-config package:\n%s", section)
	}
}
