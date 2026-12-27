package framework

import (
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/role"
)

func TestOptimizedKeysFollowLoadedModules(t *testing.T) {
	graph, err := NewGraph(Declarations{Modules: []Module{
		{Name: "Base", Kind: Library},
		{Name: "Face", Kind: Library, Imports: Imports("Base")},
	}})
	if err != nil {
		t.Fatal(err)
	}
	optimized := Release
	optimized.PackageOptimization = PackageOptimization
	for _, test := range []struct {
		role   string
		config Configuration
		want   string
	}{
		{role.Linux, Release, "interface"},
		{role.Linux, optimized, "module"},
		// Hosts of the macOS role differ in Xcode's patch release, which an
		// interface names and a contract does not.
		{role.MacOS, Release, "contract"},
		{role.MacOS, optimized, "module"},
	} {
		build := Build{Graph: graph, Configuration: test.config, Role: test.role}
		base, face := build.CompileTask("Base"), build.compilation(graph.Module("Face"))
		if got := face.keyed(); len(got) != 1 || got[0].Producer != base || got[0].Slot != test.want {
			t.Errorf("%s %s keys on %v, want the %s of %s", test.role, test.config.Name, got, test.want, base)
		}
		// A client starts early only on what it declares it reads and its
		// producer hands on.
		producer := build.compile(graph.Module("Base"))
		if !slices.Contains(face.reads()[base], test.want) || !slices.Contains(producer.Outputs, test.want) || !slices.Contains(producer.Early, test.want) {
			t.Errorf("%s %s reads %v of %v, handed on as %v", test.role, test.config.Name, face.reads()[base], producer.Outputs, producer.Early)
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
		if got := build.compile(face).Needs; !slices.Equal(got, []string{build.CompileTask("Base")}) {
			t.Errorf("%s compile needs %v", owner, got)
		}
		if got := build.public(face).Needs; !slices.Equal(got, []string{build.CompileTask("Base"), build.CompileTask("Face")}) {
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
	if is := build.compilation(graph.Module("Face")); !reflect.DeepEqual(compiled, is) {
		t.Fatalf("the compile's description changed:\n%+v\n%+v", compiled, is)
	}
}
