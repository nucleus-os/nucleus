package docc

import (
	"os"
	"path/filepath"
	"testing"
)

func TestDocumentationFollowsPublicDependenciesThroughFacades(t *testing.T) {
	sdk := pkg{
		facades: []string{"App", "Base"},
		paths:   map[string]string{},
		dependencies: map[string][]string{
			"App":  {"Base", "UI", "Private"},
			"Base": {"Geometry"},
		},
	}
	for module, source := range map[string]string{
		"App":      "@_exported import Base\n@_exported import UI\nimport Private\n@_exported import OtherPlatform",
		"Base":     "@_exported import Geometry",
		"Geometry": "", "UI": "", "Private": "", "OtherPlatform": "",
	} {
		dir := t.TempDir()
		sdk.paths[module] = dir
		if err := os.WriteFile(filepath.Join(dir, "Main.swift"), []byte(source), 0644); err != nil {
			t.Fatal(err)
		}
	}
	modules, err := sdk.documented()
	if err != nil {
		t.Fatal(err)
	}
	if len(modules) != 2 || !modules["UI"] || !modules["Geometry"] {
		t.Fatalf("expected the two defining modules, got %v", modules)
	}
}
