package framework

import (
	"fmt"
	"slices"
)

// Graph is every declared module, each after the modules it imports.
type Graph struct {
	Modules []Module
	index   map[string]int
}

// Products are the libraries Nucleus ships, the roots every platform builds
// beside its tests and executables.
var Products = []Import{
	{Name: "Nucleus"}, {Name: "NucleusEngine"}, {Name: "NucleusFoundation"},
	only("NucleusDesktop", Linux), only("NucleusSessionProtocol", Linux),
}

// Declared is the graph of Nucleus and the third-party modules it imports.
func Declared() (Graph, error) {
	return NewGraph(append(slices.Clone(thirdParty), Nucleus...))
}

// NewGraph indexes modules after checking that names are unique and that
// every module imports only modules declared before it.
func NewGraph(modules []Module) (Graph, error) {
	graph := Graph{Modules: modules, index: map[string]int{}}
	for i, module := range modules {
		if _, ok := graph.index[module.Name]; ok {
			return Graph{}, fmt.Errorf("%s is declared twice", module.Name)
		}
		for _, imported := range module.Imports {
			if _, ok := graph.index[imported.Name]; !ok {
				if slices.ContainsFunc(modules[i+1:], func(m Module) bool { return m.Name == imported.Name }) {
					return Graph{}, fmt.Errorf("%s imports %s, which is not below it", module.Name, imported.Name)
				}
				return Graph{}, fmt.Errorf("%s imports %s, which is not declared", module.Name, imported.Name)
			}
		}
		graph.index[module.Name] = i
	}
	return graph, nil
}

// Module returns the declaration named name.
func (graph Graph) Module(name string) Module {
	return graph.Modules[graph.index[name]]
}

// imports are module's imports on platform.
func (graph Graph) imports(module Module, platform Platform) []string {
	var names []string
	for _, imported := range module.Imports {
		if on(imported.Platforms, platform) {
			names = append(names, imported.Name)
		}
	}
	return names
}

// Closure returns names and everything they import on platform, lowest
// first.
func (graph Graph) Closure(names []string, platform Platform) []string {
	reached := map[int]bool{}
	var visit func(name string)
	visit = func(name string) {
		i := graph.index[name]
		if reached[i] {
			return
		}
		reached[i] = true
		for _, imported := range graph.imports(graph.Modules[i], platform) {
			visit(imported)
		}
	}
	for _, name := range names {
		visit(name)
	}
	var ordered []string
	for i, module := range graph.Modules {
		if reached[i] {
			ordered = append(ordered, module.Name)
		}
	}
	return ordered
}

// rootPlatforms are where a root builds when it names none.
var rootPlatforms = []Platform{MacOS, Linux}

// Present returns the modules platform builds: its tests, executables, and
// products, and everything they import there.
func (graph Graph) Present(platform Platform) map[string]bool {
	var roots []string
	for _, module := range graph.Modules {
		if module.Kind != TestSuite && module.Kind != Executable {
			continue
		}
		platforms := module.Platforms
		if len(platforms) == 0 {
			platforms = rootPlatforms
		}
		if slices.Contains(platforms, platform) {
			roots = append(roots, module.Name)
		}
	}
	for _, product := range Products {
		if on(product.Platforms, platform) {
			roots = append(roots, product.Name)
		}
	}
	present := map[string]bool{}
	for _, name := range graph.Closure(roots, platform) {
		present[name] = true
	}
	return present
}

// unit is the shared library module's code links into.
func (graph Graph) unit(name string) string {
	if unit := graph.Module(name).Unit; unit != "" {
		return unit
	}
	return name
}

// members are the modules whose code links into unit, lowest first.
func (graph Graph) members(unit string) []string {
	var names []string
	for _, module := range graph.Modules {
		if module.Name == unit || module.Unit == unit {
			names = append(names, module.Name)
		}
	}
	return names
}

// usesSkia reports whether a module or anything it imports on platform
// reads Skia's headers.
func (graph Graph) usesSkia(name string, platform Platform) bool {
	return slices.ContainsFunc(graph.Closure([]string{name}, platform), func(name string) bool {
		return graph.Module(name).Skia
	})
}
