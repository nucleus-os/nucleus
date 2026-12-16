package notices_test

import (
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/notices"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
)

func TestSDKLicenses(t *testing.T) {
	const root = "../../.."
	graph := catalog.Graph()
	for _, platform := range []framework.Platform{framework.Linux, framework.MacOS} {
		products := sdk.Products(graph, platform)
		if err := notices.CheckSDK(root, graph, platform, products); err != nil {
			t.Error(err)
		}
	}
	err := notices.CheckSDK(root, graph, framework.Linux, []string{"WaylandServerDispatch"})
	if err == nil || !strings.Contains(err.Error(), "WaylandServerDispatch") {
		t.Fatalf("expected server dispatch to be excluded from the SDK: %v", err)
	}
	// Every module of either product is refused, whatever its kind.
	protected := map[string]int{}
	for _, module := range graph.Modules {
		for _, product := range []string{"desktop/compositor/", "desktop/shell/"} {
			if !strings.HasPrefix(module.Path, product) {
				continue
			}
			protected[product]++
			err := notices.CheckSDK(root, graph, framework.Linux, []string{module.Name})
			if err == nil || !strings.Contains(err.Error(), "GPL-3.0-only") {
				t.Errorf("expected %s to be excluded from the SDK: %v", module.Name, err)
			}
		}
	}
	if protected["desktop/compositor/"] == 0 || protected["desktop/shell/"] == 0 {
		t.Fatalf("a product declares no module under its root: %v", protected)
	}
	for _, name := range []string{"CompositorPolicy", "ShellProduct", "NucleusShellPamHelper"} {
		err := notices.CheckSDK(root, graph, framework.Linux, []string{name})
		if err == nil || !strings.Contains(err.Error(), "GPL-3.0-only") {
			t.Errorf("expected %s to be excluded from the SDK: %v", name, err)
		}
	}
}

// A product's implementation reaches the SDK through any dependency, not
// only a source import.
func TestSDKRejectsEveryReachIntoAProduct(t *testing.T) {
	library := func(name, path string, imports ...framework.Import) framework.Module {
		return framework.Module{Name: name, Kind: framework.Library, Path: path, Imports: imports}
	}
	policy := library("Policy", "desktop/compositor/Sources/Policy")
	tests := map[string][]framework.Module{
		"direct":     {policy, library("SDK", "sdk/Sources/SDK", framework.Import{Name: "Policy"})},
		"transitive": {policy, library("Middle", "frameworks/Sources/Middle", framework.Import{Name: "Policy"}), library("SDK", "sdk/Sources/SDK", framework.Import{Name: "Middle"})},
		"link-only":  {policy, library("SDK", "sdk/Sources/SDK", framework.Import{Name: "Policy", Use: framework.LinkOnly})},
		"header":     {policy, library("SDK", "sdk/Sources/SDK", framework.Import{Name: "Policy", Use: framework.Header})},
		"native": {
			{Name: "PamC", Kind: framework.CLibrary, Path: "desktop/shell/Sources/PamC"},
			library("SDK", "sdk/Sources/SDK", framework.Import{Name: "PamC"}),
		},
		"executable": {
			{Name: "Helper", Kind: framework.Executable, Path: "desktop/shell/Sources/Helper"},
			library("SDK", "sdk/Sources/SDK", framework.Import{Name: "Helper"}),
		},
		"shared unit": {
			{Name: "Bridge", Kind: framework.CLibrary, Unit: "Shared", Path: "backends/Sources/Bridge"},
			{Name: "Effects", Kind: framework.CLibrary, Unit: "Shared", Path: "desktop/compositor/Sources/Effects"},
			library("SDK", "sdk/Sources/SDK", framework.Import{Name: "Bridge"}),
		},
		"platform": {policy, library("SDK", "sdk/Sources/SDK", framework.Import{Name: "Policy", Platforms: []framework.Platform{framework.Linux}})},
	}
	for name, modules := range tests {
		graph, err := framework.NewGraph(framework.Declarations{Modules: modules})
		if err != nil {
			t.Fatal(name, err)
		}
		err = notices.CheckSDK("../../..", graph, framework.Linux, []string{"SDK"})
		if err == nil || !strings.Contains(err.Error(), "GPL-3.0-only") {
			t.Errorf("%s: expected the product to be excluded from the SDK: %v", name, err)
		}
	}
	// The same import leaves the target that does not carry it.
	graph, err := framework.NewGraph(framework.Declarations{Modules: tests["platform"]})
	if err != nil {
		t.Fatal(err)
	}
	if err := notices.CheckSDK("../../..", graph, framework.MacOS, []string{"SDK"}); err != nil {
		t.Error(err)
	}
}
