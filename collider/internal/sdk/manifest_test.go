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

func TestDocumentationSectionDeclaresEachProduct(t *testing.T) {
	graph := declared(t)
	section, err := section(graph, MacOS)
	if err != nil {
		t.Fatal(err)
	}
	for _, product := range Products(graph, MacOS.Platform) {
		if !strings.Contains(section, `.target(name: "`+product+`"`) {
			t.Errorf("the section declares no %s target", product)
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
