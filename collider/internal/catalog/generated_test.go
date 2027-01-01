package catalog

import (
	"path/filepath"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
)

// Each generator's committed roots hold files, so its check compares the
// producer's tree with something.
func TestGeneratedRootsAreCommitted(t *testing.T) {
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	for _, generator := range Generators {
		for _, root := range generator.Roots {
			sources, err := identity.GitSources(t.Context(), workspace, []string{root})
			if err != nil {
				t.Fatal(err)
			}
			if len(sources) == 0 {
				t.Errorf("%s writes %s, where the checkout holds no file", generator.Name, root)
			}
		}
	}
}
