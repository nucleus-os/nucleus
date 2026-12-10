package framework

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/role"
)

func TestImportsMustBeDeclaredAndBelow(t *testing.T) {
	graph, err := NewGraph([]Module{
		{Name: "Base", Kind: Library, Path: "base"},
		{Name: "Middle", Kind: Library, Path: "middle", Imports: []Import{{Name: "Base"}}},
		{Name: "LinuxOnly", Kind: Library, Path: "linux", Platforms: []Platform{Linux}},
		{Name: "Top", Kind: Library, Path: "top", Imports: []Import{{Name: "Middle"}, only("LinuxOnly", Linux)}},
		{Name: "Aside", Kind: Library, Path: "aside"},
	})
	if err != nil {
		t.Fatal(err)
	}
	directory := t.TempDir()
	check := func(module, source string) error {
		path := filepath.Join(directory, module+".swift")
		if err := os.WriteFile(path, []byte(source), 0o644); err != nil {
			t.Fatal(err)
		}
		return graph.checkImports(graph.Module(module), []string{path})
	}
	// Transitive, platform-guarded, system, and attributed imports pass.
	if err := check("Top", "import Base\n#if os(Linux)\ninternal import LinuxOnly\n#endif\nimport Foundation\n@preconcurrency public import Middle\n"); err != nil {
		t.Fatalf("declared imports: %v", err)
	}
	if err := check("Base", "internal import Top\n"); err == nil || !strings.Contains(err.Error(), "Base imports Top, which is above it") {
		t.Fatalf("upward import: %v", err)
	}
	if err := check("Middle", "import Aside\n"); err == nil || !strings.Contains(err.Error(), "Middle imports Aside, which its declaration does not list") {
		t.Fatalf("undeclared import: %v", err)
	}
}

// Every first-party module's sources import only what its declaration
// reaches.
func TestDeclaredModulesImportWhatTheyDeclare(t *testing.T) {
	graph, err := Declared()
	if err != nil {
		t.Fatal(err)
	}
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	build := Build{Graph: graph, Role: role.MacOS}
	for _, module := range graph.Modules {
		if module.Package != "" {
			continue
		}
		files, err := build.sourceFiles(filepath.Join(workspace, module.Path), module, ".swift")
		if err != nil {
			t.Fatalf("%s: %v", module.Name, err)
		}
		if err := graph.checkImports(module, files); err != nil {
			t.Error(err)
		}
	}
}
