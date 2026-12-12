package framework

import (
	"fmt"
	"os"
	"regexp"
	"slices"
	"strings"
)

// Graph is the declarations indexed: every module after the modules it
// imports. It is what the planner resolves each task's inputs from; a task's
// run reads only what was resolved for it.
type Graph struct {
	Declarations
	index map[string]int
	// checks remembers the import checks made of the graph's modules.
	checks *importChecks
}

// NewGraph indexes declarations after checking that module names are
// unique, that every module imports only modules declared before it, and
// that every product and package a module names is declared.
func NewGraph(declared Declarations) (Graph, error) {
	modules := declared.Modules
	graph := Graph{Declarations: declared, index: map[string]int{}, checks: &importChecks{state: map[string]*importCheck{}}}
	packages := map[string]bool{}
	for _, pkg := range declared.Packages {
		if packages[pkg.Name] {
			return Graph{}, fmt.Errorf("package %s is declared twice", pkg.Name)
		}
		packages[pkg.Name] = true
	}
	for i, module := range modules {
		if module.Package != "" && !packages[module.Package] {
			return Graph{}, fmt.Errorf("%s comes from package %s, which is not declared", module.Name, module.Package)
		}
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
	for _, product := range declared.Products {
		if _, ok := graph.index[product.Name]; !ok {
			return Graph{}, fmt.Errorf("product %s is not a declared module", product.Name)
		}
	}
	return graph, nil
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

// swiftImport matches a Swift import declaration's module name, after any
// attributes, access level, and declaration kind.
var swiftImport = regexp.MustCompile(`^\s*(?:@\w+\s+)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?([A-Za-z_][A-Za-z0-9_]*)`)

// checkImports fails when one of module's sources imports a declared
// module its declaration does not reach on any platform: an undeclared
// import, or an upward one, which would make the graph a cycle. Sources may
// guard a platform's imports with #if, so every platform's closure counts.
func (graph Graph) checkImports(module Module, files []string) error {
	declared := map[string]bool{}
	for _, platform := range []Platform{MacOS, Linux, Android} {
		for _, name := range graph.Closure(graph.imports(module, platform), platform) {
			declared[name] = true
		}
	}
	for _, file := range files {
		data, err := os.ReadFile(file)
		if err != nil {
			return err
		}
		for line := range strings.Lines(string(data)) {
			match := swiftImport.FindStringSubmatch(line)
			if match == nil {
				continue
			}
			name := match[1]
			if _, ok := graph.index[name]; !ok || name == module.Name || declared[name] {
				continue
			}
			for _, platform := range []Platform{MacOS, Linux, Android} {
				if slices.Contains(graph.Closure([]string{name}, platform), module.Name) {
					return fmt.Errorf("%s imports %s, which is above it: %s depends on %s, and a framework imports only frameworks below it", module.Name, name, name, module.Name)
				}
			}
			return fmt.Errorf("%s imports %s, which its declaration does not list; add it to %s's Imports", module.Name, name, module.Name)
		}
	}
	return nil
}
