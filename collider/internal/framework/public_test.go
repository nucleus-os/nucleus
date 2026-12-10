package framework

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestPublicInterfaceRejectsImplementationImports(t *testing.T) {
	graph, err := NewGraph([]Module{
		{Name: "Base", Kind: Library, Public: true, Path: "base"},
		{Name: "Detail", Kind: Library, Path: "detail"},
		{Name: "Face", Kind: Library, Public: true, Path: "face", Imports: imports("Base", "Detail")},
	})
	if err != nil {
		t.Fatal(err)
	}
	build := Build{Graph: graph}
	face := graph.Modules[graph.index["Face"]]
	path := filepath.Join(t.TempDir(), "Face.swiftinterface")
	write := func(text string) {
		if err := os.WriteFile(path, []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	write("// swift-module-flags: -module-name Face\npublic import Base\nimport Swift\npublic import Darwin.C\n")
	if err := build.checkPublicImports(face, path); err != nil {
		t.Fatalf("public and system imports: %v", err)
	}

	write("import Base\n@_exported import Detail\n")
	err = build.checkPublicImports(face, path)
	if err == nil || !strings.Contains(err.Error(), "Face") || !strings.Contains(err.Error(), "Detail") {
		t.Fatalf("leaked implementation import: %v", err)
	}
}
