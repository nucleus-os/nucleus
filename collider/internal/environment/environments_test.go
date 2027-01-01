package environment

import (
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
)

// A tree leaves out the packages of the trees it is declared over, so a
// root that layers it without one of them lacks files its programs and
// libraries load.
func TestEveryRootLayersTheTreesItsLayersAreOver(t *testing.T) {
	declaration, err := ReadDeclaration("../../..")
	if err != nil {
		t.Fatal(err)
	}
	roots := map[string]linuxroot.Environment{
		"Compile": linuxroot.Compile, "Cross": linuxroot.Cross, "BrowserRun": linuxroot.BrowserRun,
		"Base": linuxroot.Base, "Web": linuxroot.Web, "WebRuntime": linuxroot.WebRuntime,
		"System": linuxroot.System, "TestRun": linuxroot.TestRun, "AndroidNative": linuxroot.AndroidNative,
		"AndroidSwift": linuxroot.AndroidSwift, "AndroidPackage": linuxroot.AndroidPackage,
	}
	const prefix = "environment."
	for name, root := range roots {
		for _, layer := range root.Layers {
			tree, ok := declaration.Trees[strings.TrimPrefix(layer, prefix)]
			if !ok {
				t.Errorf("%s layers %s, which %s does not declare", name, layer, DeclarationFile)
				continue
			}
			for _, lower := range tree.Over {
				if !slices.Contains(root.Layers, prefix+lower) {
					t.Errorf("%s layers %s without %s, which that tree is declared over", name, layer, prefix+lower)
				}
			}
		}
	}
}
