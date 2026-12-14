package framework

import (
	"slices"
	"testing"
)

func TestProgramCarriesHelpersOfLinkedLibraries(t *testing.T) {
	graph, err := NewGraph(Declarations{Modules: []Module{
		{Name: "Private", Kind: Library},
		{Name: "Copier", Kind: Executable, Imports: Imports("Private")},
		{Name: "Server", Kind: Library, Imports: Imports("Copier")},
		{Name: "Runtime", Kind: Library, Imports: Imports("Server")},
		{Name: "App", Kind: Executable, Imports: Imports("Runtime")},
		{Name: "Suite", Kind: TestSuite, Imports: Imports("Runtime", "Copier")},
	}})
	if err != nil {
		t.Fatal(err)
	}
	build := Build{Graph: graph}
	for _, name := range []string{"App", "Suite"} {
		module := graph.Module(name)
		if got := build.executables(module); !slices.Equal(got, []string{"Copier"}) {
			t.Errorf("%s carries %v", name, got)
		}
		if got := build.linkDependencies(module); !slices.Equal(got, []string{"Server", "Runtime"}) {
			t.Errorf("%s links %v", name, got)
		}
	}
}
