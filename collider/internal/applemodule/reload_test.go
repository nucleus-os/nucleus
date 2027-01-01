package applemodule

import (
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
)

func TestTestableConsumerRequiresTheCompleteModule(t *testing.T) {
	root := t.TempDir()
	if err := os.Mkdir(filepath.Join(root, "tests"), 0755); err != nil {
		t.Fatal(err)
	}
	source := "import Shapes\n@testable\nimport Drawing\n"
	if err := os.WriteFile(filepath.Join(root, "tests", "Client.swift"), []byte(source), 0644); err != nil {
		t.Fatal(err)
	}
	graph, err := framework.NewGraph(framework.Declarations{Modules: []framework.Module{
		{Name: "Drawing", Kind: framework.Library},
		{Name: "Shapes", Kind: framework.Library},
		{Name: "Client", Kind: framework.TestSuite, Path: "tests", Imports: []framework.Import{{Name: "Drawing"}, {Name: "Shapes"}}},
	}})
	if err != nil {
		t.Fatal(err)
	}
	b := framework.Build{Graph: graph, Role: role.MacOS, Configuration: framework.Release}
	tasks := b.Tasks([]string{"Client"})
	Attach(tasks, b)
	var required []string
	for _, candidate := range tasks {
		if candidate.TestableImports != nil {
			imports, err := candidate.TestableImports(root)
			if err != nil {
				t.Fatal(err)
			}
			required = append(required, imports...)
		}
	}
	if !slices.Equal(required, []string{"Drawing"}) {
		t.Fatalf("need internals only for Drawing, got %v", required)
	}
}
