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

// C++ that calls a Swift library through its header imports the library and
// links into its unit, so nothing imports the C++. The unit still links it,
// with what only it imports.
func TestAUnitBuildsTheMembersNothingImports(t *testing.T) {
	graph, err := NewGraph(Declarations{Modules: []Module{
		{Name: "Core", Kind: CLibrary},
		{Name: "Values", Kind: Library, CompatibilityHeader: true},
		{Name: "ValuesBridge", Kind: CLibrary, Unit: "Values", Imports: Imports("Values", "Core")},
		{Name: "App", Kind: Executable, Imports: Imports("Values")},
	}})
	if err != nil {
		t.Fatal(err)
	}
	build := Build{Graph: graph, Role: "linux-x86_64"}
	var names []string
	for _, declared := range build.Tasks([]string{"App"}) {
		names = append(names, declared.Name)
	}
	for _, want := range []string{build.CompileTask("ValuesBridge"), build.CompileTask("Core"), build.LinkTask("Core")} {
		if !slices.Contains(names, want) {
			t.Errorf("the build of App lacks %s, of %v", want, names)
		}
	}
	if members := build.linkage("Values").Members; len(members) != 2 || members[0].Module != "Values" {
		t.Errorf("the unit links %v, want the Swift library first", members)
	}
	// The bridge reads the library's header, which lies in its interface.
	for _, imported := range build.compilation(graph.Module("ValuesBridge")).loaded() {
		if imported.Slot != "interface" {
			t.Errorf("the bridge loads %s of %s", imported.Slot, imported.Module)
		}
	}
}
