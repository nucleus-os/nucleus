package framework

import (
	"fmt"
	"slices"
	"strings"
)

// Graph is the declarations indexed: every module after the modules it
// imports. It is what the planner resolves each task's inputs from; a task's
// run reads only what was resolved for it.
type Graph struct {
	Declarations
	index map[string]int
}

// NewGraph checks identities and orders modules after their prerequisites.
// Preserve declaration order among independent traversals. A gray vertex
// identifies the exact portion of the traversal that closes a cycle.
func NewGraph(declared Declarations) (Graph, error) {
	g := Graph{Declarations: declared, index: map[string]int{}}
	g.Modules = nil
	packages := map[string]bool{}
	for _, pkg := range declared.Packages {
		if packages[pkg.Name] {
			return Graph{}, fmt.Errorf("package %s is declared twice", pkg.Name)
		}
		packages[pkg.Name] = true
	}
	modules := make(map[string]Module, len(declared.Modules))
	for _, m := range declared.Modules {
		if m.Package != "" && !packages[m.Package] {
			return Graph{}, fmt.Errorf("%s comes from package %s, which is not declared", m.Name, m.Package)
		}
		if _, ok := modules[m.Name]; ok {
			return Graph{}, fmt.Errorf("%s is declared twice", m.Name)
		}
		modules[m.Name] = m
	}
	var stack []string
	var visit func(Module) error
	visit = func(m Module) error {
		if g.Declared(m.Name) {
			return nil
		}
		if i := slices.Index(stack, m.Name); i >= 0 {
			return fmt.Errorf("dependency cycle: %s", strings.Join(append(stack[i:], m.Name), " -> "))
		}
		stack = append(stack, m.Name)
		for _, edge := range m.Imports {
			next, ok := modules[edge.Name]
			if !ok {
				return fmt.Errorf("%s imports %s, which is not declared", m.Name, edge.Name)
			}
			if err := visit(next); err != nil {
				return err
			}
		}
		stack = stack[:len(stack)-1]
		g.index[m.Name] = len(g.Modules)
		g.Modules = append(g.Modules, m)
		return nil
	}
	for _, m := range declared.Modules {
		if err := visit(m); err != nil {
			return Graph{}, err
		}
	}
	for _, product := range declared.Products {
		if !g.Declared(product.Name) {
			return Graph{}, fmt.Errorf("product %s is not a declared module", product.Name)
		}
	}
	return g, nil
}

// Declared reports whether a module is named name.
func (graph Graph) Declared(name string) bool {
	_, ok := graph.index[name]
	return ok
}

// Package returns the declared package named name.
func (graph Graph) Package(name string) (Package, bool) {
	index := slices.IndexFunc(graph.Packages, func(pkg Package) bool { return pkg.Name == name })
	if index < 0 {
		return Package{}, false
	}
	return graph.Packages[index], true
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

// Present returns the modules platform builds: its roots and everything
// they import there.
func (graph Graph) Present(platform Platform) map[string]bool {
	present := map[string]bool{}
	for _, name := range graph.Closure(graph.Roots(platform), platform) {
		present[name] = true
	}
	return present
}

// Roots are the modules platform builds for their own sake: its tests,
// executables, and products.
func (graph Graph) Roots(platform Platform) []string {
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
	for _, product := range graph.Products {
		if on(product.Platforms, platform) {
			roots = append(roots, product.Name)
		}
	}
	return roots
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
