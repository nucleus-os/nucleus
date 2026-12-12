package framework

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestImportsMustBeDeclaredAndBelow(t *testing.T) {
	graph, err := NewGraph(Declarations{Modules: []Module{
		{Name: "Base", Kind: Library, Path: "base"},
		{Name: "Middle", Kind: Library, Path: "middle", Imports: []Import{{Name: "Base"}}},
		{Name: "LinuxOnly", Kind: Library, Path: "linux", Platforms: []Platform{Linux}},
		{Name: "Top", Kind: Library, Path: "top", Imports: []Import{{Name: "Middle"}, Only("LinuxOnly", Linux)}},
		{Name: "Aside", Kind: Library, Path: "aside"},
	}})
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

func TestDeclarationsMustNameWhatIsDeclared(t *testing.T) {
	for name, declared := range map[string]Declarations{
		"is declared twice":           {Modules: []Module{{Name: "A"}, {Name: "A"}}},
		"which is not below it":       {Modules: []Module{{Name: "A", Imports: Imports("B")}, {Name: "B"}}},
		"which is not declared":       {Modules: []Module{{Name: "A", Imports: Imports("B")}}},
		"product B is not a declared": {Modules: []Module{{Name: "A"}}, Products: []Import{{Name: "B"}}},
		"package p, which is not":     {Modules: []Module{{Name: "A", Package: "p"}}},
		"package p is declared twice": {Packages: []Package{{Name: "p"}, {Name: "p"}}},
	} {
		if _, err := NewGraph(declared); err == nil || !strings.Contains(err.Error(), name) {
			t.Errorf("%s: %v", name, err)
		}
	}
}
