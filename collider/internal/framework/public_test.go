package framework

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

func TestShippingKeysFollowLoadedModules(t *testing.T) {
	graph, err := NewGraph(Declarations{Modules: []Module{
		{Name: "Base", Kind: Library},
		{Name: "Face", Kind: Library, Imports: Imports("Base")},
	}})
	if err != nil {
		t.Fatal(err)
	}
	optimized := Release
	optimized.PackageOptimization = []string{"-package-cmo"}
	for _, config := range []Configuration{Release, optimized} {
		build := Build{Graph: graph, Configuration: config, Role: role.MacOS}
		c := build.compilation(graph.Module("Face"))
		want := "interface"
		if len(config.PackageOptimization) != 0 {
			want = "module"
		}
		if got := c.keyed()[build.CompileTask("Base")]; got != want {
			t.Errorf("%s consumed %q, want %q", config.Name, got, want)
		}
	}
}

func TestLinkOnlyDependencyDoesNotSupplyInterfaces(t *testing.T) {
	graph, err := NewGraph(Declarations{Modules: []Module{
		{Name: "Base", Kind: Library, Public: true},
		{Name: "Provider", Kind: Library, Public: true, Imports: Imports("Base")},
		{Name: "Adapter", Kind: Library, Imports: Imports("Provider")},
		{Name: "Face", Kind: Library, Public: true, Imports: []Import{
			{Name: "Base"}, {Name: "Adapter", Use: LinkOnly},
		}},
	}})
	if err != nil {
		t.Fatal(err)
	}
	for _, owner := range []string{role.Linux, role.MacOS} {
		build := Build{Graph: graph, Configuration: Release, Role: owner}
		face := graph.Module("Face")
		if got := build.CompileDependencies(face); !slices.Equal(got, []string{"Base"}) {
			t.Errorf("%s import closure contains %v", owner, got)
		}
		// A Linux task also needs its environment's trees.
		var environment []string
		if owner == role.Linux {
			environment = linuxroot.Compile.Tasks()
		}
		if got := build.compile(face).Needs; !slices.Equal(got, append(slices.Clone(environment), build.CompileTask("Base"))) {
			t.Errorf("%s compile needs %v", owner, got)
		}
		if got := build.public(face).Needs; !slices.Equal(got, append(slices.Clone(environment), build.CompileTask("Base"), build.CompileTask("Face"))) {
			t.Errorf("%s interface check needs %v", owner, got)
		}
		if got := build.linkage("Face").Units; !slices.Equal(got, []string{"Base", "Provider", "Adapter"}) {
			t.Errorf("%s links %v", owner, got)
		}
	}
}

func TestPublicInterfaceRejectsImplementationImports(t *testing.T) {
	declared := Declarations{Modules: []Module{
		{Name: "Base", Kind: Library, Public: true, Path: "base"},
		{Name: "Detail", Kind: Library, Path: "detail"},
		{Name: "Face", Kind: Library, Public: true, Path: "face", Imports: Imports("Base", "Detail")},
	}}
	graph, err := NewGraph(declared)
	if err != nil {
		t.Fatal(err)
	}
	build := Build{Graph: graph, Configuration: Release, Role: role.Linux}
	face := build.exposure(graph.Module("Face"))
	path := filepath.Join(t.TempDir(), "Face.swiftinterface")
	write := func(text string) {
		if err := os.WriteFile(path, []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	write("// swift-module-flags: -module-name Face\npublic import Base\nimport Swift\npublic import Darwin.C\n")
	imported, err := face.check(path)
	if err != nil || !slices.Equal(imported, []string{"Base", "Darwin", "Swift"}) {
		t.Fatalf("public and system imports: %v, %v", imported, err)
	}

	write("import Base\n@_exported import Detail\n")
	_, err = face.check(path)
	if err == nil || !strings.Contains(err.Error(), "Face") || !strings.Contains(err.Error(), "Detail") {
		t.Fatalf("leaked implementation import: %v", err)
	}

	// Policy alone: a module that stops being public changes the check's
	// description, so the check reruns over the interface it already has
	// and rejects the import, while the compile's description is unchanged.
	write("public import Base\n")
	before, compiled := face, build.compilation(graph.Module("Face"))
	declared.Modules = slices.Clone(declared.Modules)
	declared.Modules[0].Public = false
	if graph, err = NewGraph(declared); err != nil {
		t.Fatal(err)
	}
	build.Graph = graph
	after := build.exposure(graph.Module("Face"))
	if slices.Equal(before.Implementation, after.Implementation) {
		t.Fatalf("the check's description did not change: %v", after.Implementation)
	}
	if _, err := after.check(path); err == nil || !strings.Contains(err.Error(), "Base") {
		t.Fatalf("newly forbidden import: %v", err)
	}
	was, _ := described(compiled)
	is, _ := described(build.compilation(graph.Module("Face")))
	if !slices.Equal(was, is) {
		t.Fatalf("the compile's description changed:\n%s\n%s", was, is)
	}
}
