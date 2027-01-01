package framework

import (
	"reflect"
	"slices"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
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

// The check of a public framework is given the public frameworks it may import
// and forbidden the others. Which are public is policy alone: a module that
// stops being public changes what the check is given, so it judges the
// interface it already has again, and not what the compile is given.
func TestTheInterfaceCheckFollowsPolicy(t *testing.T) {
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
	given := func() (loaded, forbidden []string) {
		exposure := build.exposure(build.Graph.Module("Face"))
		for _, imported := range exposure.Interfaces {
			loaded = append(loaded, imported.Module)
		}
		return loaded, exposure.Implementation
	}
	if loaded, forbidden := given(); !slices.Equal(loaded, []string{"Base", "Face"}) || !slices.Equal(forbidden, []string{"Detail"}) {
		t.Fatalf("the check loads %v and forbids %v", loaded, forbidden)
	}
	// Every output the check waits for is one a compile hands on early.
	check := build.public(graph.Module("Face"))
	for _, name := range []string{"Base", "Face"} {
		producer := build.compile(graph.Module(name))
		if reads := check.Reads[producer.Name]; len(reads) == 0 || slices.ContainsFunc(reads, func(slot string) bool { return !slices.Contains(producer.Early, slot) }) {
			t.Errorf("the check reads %v of %s, which hands on %v early", reads, producer.Name, producer.Early)
		}
	}
	compiled := build.compilation(graph.Module("Face"))
	declared.Modules = slices.Clone(declared.Modules)
	declared.Modules[0].Public = false
	if graph, err = NewGraph(declared); err != nil {
		t.Fatal(err)
	}
	build.Graph = graph
	if loaded, forbidden := given(); !slices.Equal(loaded, []string{"Face"}) || !slices.Equal(forbidden, []string{"Base", "Detail"}) {
		t.Fatalf("with Base no longer public, the check loads %v and forbids %v", loaded, forbidden)
	}
	if is := build.compilation(graph.Module("Face")); !reflect.DeepEqual(compiled, is) {
		t.Fatalf("the compile's description changed:\n%+v\n%+v", compiled, is)
	}
}
