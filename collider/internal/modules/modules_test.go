package modules

import (
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// Every first-party module's sources import only what its declaration
// reaches, on each role that builds it.
func TestDeclaredModulesImportWhatTheyDeclare(t *testing.T) {
	graph, err := framework.NewGraph(Declared())
	if err != nil {
		t.Fatal(err)
	}
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	for _, owner := range []string{role.MacOS, role.Linux} {
		build := framework.Build{Graph: graph, Role: owner}
		for _, module := range graph.Modules {
			if module.Package != "" {
				continue
			}
			if err := build.CheckImports(workspace, module); err != nil {
				t.Errorf("%s: %v", owner, err)
			}
		}
	}
}
