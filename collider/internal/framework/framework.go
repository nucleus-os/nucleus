// Package framework builds Nucleus's frameworks with swiftc: each compiles
// once per configuration against the interfaces of the frameworks it
// imports, links against their libraries, and runs its tests from a runner
// linked against the libraries it reaches.
package framework

import (
	"fmt"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

const recipe = identity.Module + "/internal/framework"

// Framework is one Swift module built as a library-evolution shared library.
type Framework struct {
	Name string
	// Sources is the directory of its Swift sources, relative to the
	// checkout.
	Sources string
	// Imports are the frameworks it imports directly, each below it.
	Imports []string
}

// Tests is a framework's test module, run by a Swift Testing runner.
type Tests struct {
	Name    string
	Sources string
	Imports []string
}

// Configuration is how a framework and its tests compile.
type Configuration struct {
	Name  string
	Flags []string
	// Sanitizer is the sanitizer the configuration instruments with.
	Sanitizer string
}

// Configurations are every configuration a framework builds in.
var Configurations = []Configuration{
	{Name: "debug", Flags: []string{"-Onone", "-DDEBUG"}},
	{Name: "release", Flags: []string{"-O"}},
	{Name: "address", Flags: []string{"-Onone", "-DDEBUG"}, Sanitizer: "address"},
	{Name: "thread", Flags: []string{"-Onone", "-DDEBUG"}, Sanitizer: "thread"},
	{Name: "undefined", Flags: []string{"-Onone", "-DDEBUG"}, Sanitizer: "undefined"},
}

// Graph is a set of frameworks and their tests, lowest first.
type Graph struct {
	Frameworks []Framework
	Tests      []Tests
}

// Foundation is the lowest layer.
var Foundation = Graph{
	Frameworks: []Framework{
		{Name: "NucleusTypes", Sources: "foundation/Sources/NucleusTypes"},
		{Name: "NucleusSynchronization", Sources: "foundation/Sources/NucleusSynchronization"},
		{Name: "NucleusDiagnostics", Sources: "foundation/Sources/NucleusDiagnostics", Imports: []string{"NucleusSynchronization"}},
		{Name: "NucleusAppHostProtocols", Sources: "foundation/Sources/NucleusAppHostProtocols", Imports: []string{"NucleusTypes"}},
		{Name: "NucleusFoundation", Sources: "foundation/Sources/NucleusFoundation",
			Imports: []string{"NucleusTypes", "NucleusDiagnostics", "NucleusAppHostProtocols"}},
	},
	Tests: []Tests{
		{Name: "NucleusTypesTests", Sources: "foundation/Tests/NucleusTypesTests", Imports: []string{"NucleusAppHostProtocols", "NucleusTypes"}},
		{Name: "NucleusDiagnosticsTests", Sources: "foundation/Tests/NucleusDiagnosticsTests", Imports: []string{"NucleusFoundation"}},
	},
}

// Roles are the roles every framework builds on.
var Roles = []string{role.MacOS, role.Linux}

// closure returns imports and everything they import, lowest first, after
// checking that every framework imports only frameworks declared before it.
func (graph Graph) closure(imports []string) ([]string, error) {
	index := map[string]int{}
	for i, framework := range graph.Frameworks {
		index[framework.Name] = i
	}
	reached := map[string]bool{}
	var visit func(name string) error
	visit = func(name string) error {
		if reached[name] {
			return nil
		}
		i, ok := index[name]
		if !ok {
			return fmt.Errorf("%s is not a declared framework", name)
		}
		reached[name] = true
		for _, imported := range graph.Frameworks[i].Imports {
			if j, ok := index[imported]; ok && j >= i {
				return fmt.Errorf("%s imports %s, which is not below it", name, imported)
			}
			if err := visit(imported); err != nil {
				return err
			}
		}
		return nil
	}
	for _, name := range imports {
		if err := visit(name); err != nil {
			return nil, err
		}
	}
	var ordered []string
	for _, framework := range graph.Frameworks {
		if reached[framework.Name] {
			ordered = append(ordered, framework.Name)
		}
	}
	return ordered, nil
}

// Check reports the first framework that imports one not below it.
func (graph Graph) Check() error {
	for _, framework := range graph.Frameworks {
		if _, err := graph.closure([]string{framework.Name}); err != nil {
			return err
		}
	}
	for _, tests := range graph.Tests {
		if _, err := graph.closure(tests.Imports); err != nil {
			return fmt.Errorf("%s: %w", tests.Name, err)
		}
	}
	return nil
}

func compileTask(name string, configuration Configuration, owner string) string {
	return "framework." + name + "." + configuration.Name + "." + owner
}

func linkTask(name string, configuration Configuration, owner string) string {
	return "framework." + name + ".library." + configuration.Name + "." + owner
}

func testTask(name string, configuration Configuration, owner string) string {
	return "test.framework." + name + "." + configuration.Name + "." + owner
}
