// Package affected sorts the test lanes a change can reach by how closely it
// touches what they test, so a developer runs those that judge the change
// and knows which others it also relinked.
//
// Nothing declares what a lane covers. A suite covers the modules it imports
// from its own area, the directory that holds both, and a module its area
// has no suite for is covered by whoever imports it.
package affected

import (
	"cmp"
	"maps"
	"path"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/explain"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/testlane"
)

// Group is how closely a change touches a lane.
type Group string

const (
	// Direct lanes cover a module whose files changed, or are such a module.
	Direct Group = "direct"
	// Contract lanes cover a module whose own code compiled differently
	// against a changed interface, or are such a module.
	Contract Group = "contract"
	// Downstream lanes read something built from the change, and the code
	// they cover is what it was. They can still fail.
	Downstream Group = "downstream"
	// Measures lanes time code that uses a module whose files changed. They
	// judge no change by themselves, since one timing says nothing without
	// another to compare it with.
	Measures Group = "measures"
)

// State says what a change did to something a module's compile writes.
type State string

const (
	Unchanged State = "unchanged"
	Changed   State = "changed"
	// Unknown: no store holds what it was before the change. It counts as
	// changed.
	Unknown State = "unknown"
)

// Effect is what a change did to a module: to the interface others compile
// against, and to its own code.
type Effect struct{ Interface, Code State }

// Module is a module whose files changed.
type Module struct {
	Name string `json:"name"`
	// Interface is empty for a module nothing compiles against: a program,
	// a suite, or what suites share. It is also empty for one that only
	// another host builds.
	Interface State `json:"interface,omitempty"`
	// Covered says some lane on the host's role covers it.
	Covered bool `json:"covered"`
}

// Lane is a lane the change reaches.
type Lane struct {
	Name  string `json:"name"`
	Role  string `json:"role"`
	Group Group  `json:"group"`
	// Modules are the changed modules that put it in its group.
	Modules []string `json:"modules,omitempty"`
	// Needs is what the lane takes that a selection never takes for it, so
	// it runs only when named.
	Needs string `json:"needs,omitempty"`
	// Passed says a passing record already judges the lane as it stands.
	Passed bool `json:"passed,omitempty"`
	// Stress names cases left to an explicit run of the complete lane.
	Stress []string `json:"stress,omitempty"`
}

// Report is what a change reaches.
type Report struct {
	Base    string   `json:"base"`
	Modules []Module `json:"modules"`
	Lanes   []Lane   `json:"lanes"`
	// Checks are the host's checks of the SDK that read the change. No lane
	// builds the SDK's own compiles or compares its interfaces.
	Checks []string `json:"checks,omitempty"`
	// Unrecorded are the importers that count as changed because no store
	// holds what they were at Base.
	Unrecorded []string `json:"unrecorded,omitempty"`
	// Unread are the changed files no task reads, so no lane judges them.
	Unread []string `json:"unread,omitempty"`
}

// Modules are the first-party modules that hold edits, in graph order, and
// those that compile a changed submodule's files.
func Modules(graph framework.Graph, edits []Edit) []framework.Module {
	var held []framework.Module
	for _, module := range graph.Modules {
		if slices.ContainsFunc(edits, func(edit Edit) bool { return holds(graph, module, edit.Path) }) {
			held = append(held, module)
		}
	}
	return held
}

func holds(graph framework.Graph, module framework.Module, name string) bool {
	if module.Package == "" {
		return within(name, module.Path) || (module.Checkout.Submodule != "" && name == module.Checkout.Submodule)
	}
	return slices.ContainsFunc(graph.Packages, func(pkg framework.Package) bool {
		return pkg.Name == module.Package && pkg.Local != "" && name == pkg.Local
	})
}

func within(name, directory string) bool {
	return name == directory || strings.HasPrefix(name, directory+"/")
}

// Compiled reports whether other modules compile against module, so that a
// change to its interface is a change to them.
func Compiled(module framework.Module) bool {
	return module.Domain != "validation" && (module.Kind == framework.Library || module.Kind == framework.CLibrary || module.Kind == framework.SystemLibrary)
}

// Resolve builds modules and returns the change's effect on each one the
// host builds.
type Resolve func(modules []string) (map[string]Effect, error)

// Reach is how far a change goes into compiled code.
type Reach struct {
	// Interfaces is what happened to each changed module's interface.
	Interfaces map[string]State
	// Altered are the other modules whose code changed, each with the
	// modules whose interfaces did it.
	Altered map[string][]string
	// Unrecorded are those of Altered that only count as changed, because
	// no store holds what they were.
	Unrecorded []string
}

// Follow finds how far the change to modules reaches into compiled code on
// build's role. An importer whose code is what it was stops there, so a
// declaration it never uses does not reach what covers it.
func Follow(graph framework.Graph, lanes []testlane.Lane, build framework.Build, modules []framework.Module, resolve Resolve) (Reach, error) {
	importers := newCoverage(graph, lanes, build).importers
	reach := Reach{Interfaces: map[string]State{}, Altered: map[string][]string{}}
	seen := map[string]bool{}
	var names []string
	for _, module := range modules {
		seen[module.Name] = true
		if Compiled(module) {
			names = append(names, module.Name)
		}
	}
	edited := true
	for len(names) > 0 {
		effects, err := resolve(names)
		if err != nil {
			return Reach{}, err
		}
		var moved []string
		for _, name := range names {
			effect, ok := effects[name]
			if !ok {
				delete(reach.Altered, name)
				continue
			}
			switch {
			case edited:
				reach.Interfaces[name] = effect.Interface
			case effect.Code == Unchanged:
				delete(reach.Altered, name)
			case effect.Code == Unknown:
				reach.Unrecorded = append(reach.Unrecorded, name)
			}
			if effect.Interface != Unchanged {
				moved = append(moved, name)
			}
		}
		edited, names = false, nil
		for _, name := range moved {
			for _, importer := range importers[name] {
				if slices.ContainsFunc(modules, func(module framework.Module) bool { return module.Name == importer }) {
					continue
				}
				if !seen[importer] {
					seen[importer], names = true, append(names, importer)
				}
				if slices.Contains(names, importer) {
					reach.Altered[importer] = append(reach.Altered[importer], name)
				}
			}
		}
	}
	return reach, nil
}

// Lanes classifies lanes for a change to modules on the role of the host,
// from what Follow found there. reached are the tasks that read the change,
// as Reached finds them.
func Lanes(graph framework.Graph, lanes []testlane.Lane, host string, modules []framework.Module, reach Reach, reached map[string]bool) ([]Module, []Lane) {
	coverage := map[string]*coverage{}
	for _, lane := range lanes {
		if coverage[lane.Build.Role] == nil {
			coverage[lane.Build.Role] = newCoverage(graph, lanes, lane.Build)
		}
	}
	direct, contract := map[string]map[string][]string{}, map[string]map[string][]string{}
	for role, covering := range coverage {
		direct[role], contract[role] = map[string][]string{}, map[string][]string{}
		note := func(roots map[string][]string, root, module string) {
			if !slices.Contains(roots[root], module) {
				roots[root] = append(roots[root], module)
			}
		}
		for _, module := range modules {
			for _, root := range covering.of(module.Name) {
				note(direct[role], root, module.Name)
			}
		}
		if role != host {
			continue
		}
		for importer, causes := range reach.Altered {
			for _, root := range covering.of(importer) {
				for _, cause := range causes {
					note(contract[role], root, cause)
				}
			}
		}
	}
	var changed []Module
	for _, module := range modules {
		covered := coverage[host] != nil && len(coverage[host].of(module.Name)) > 0
		changed = append(changed, Module{Name: module.Name, Interface: reach.Interfaces[module.Name], Covered: covered})
	}
	var found []Lane
	for _, lane := range lanes {
		entry := Lane{Name: lane.Name, Role: lane.Build.Role, Needs: needs(lane)}
		because := func(roots map[string][]string) []string {
			named := map[string]bool{}
			for _, root := range lane.Roots() {
				for _, module := range roots[root] {
					named[module] = true
				}
			}
			return slices.Sorted(maps.Keys(named))
		}
		if lane.Measure {
			for _, module := range modules {
				if slices.ContainsFunc(lane.Roots(), func(root string) bool {
					return root == module.Name || slices.Contains(coverage[entry.Role].importers[module.Name], root)
				}) {
					entry.Modules = append(entry.Modules, module.Name)
				}
			}
			if len(entry.Modules) == 0 {
				continue
			}
			entry.Group = Measures
		} else if entry.Modules = because(direct[entry.Role]); len(entry.Modules) > 0 {
			entry.Group = Direct
		} else if !strings.HasPrefix(lane.Name, "test.") {
			// A sanitizer is worth naming only for what it covers.
			continue
		} else if entry.Modules = because(contract[entry.Role]); len(entry.Modules) > 0 {
			entry.Group = Contract
		} else if reached[lane.Name] {
			entry.Group = Downstream
		} else {
			continue
		}
		found = append(found, entry)
	}
	slices.SortStableFunc(found, func(a, b Lane) int {
		order := []Group{Direct, Contract, Downstream, Measures}
		return cmp.Compare(slices.Index(order, a.Group), slices.Index(order, b.Group))
	})
	return changed, found
}

// needs is what a lane takes of the machine or of the user's time that only
// naming it asks for.
func needs(lane testlane.Lane) string {
	switch {
	case lane.Hardware != "":
		return lane.Hardware
	case lane.Build.Configuration.Sanitizer != "":
		return "a build under the " + lane.Build.Configuration.Sanitizer + " sanitizer"
	}
	return ""
}

// coverage is which lane roots, suites and programs, judge each module of
// one role's platform.
type coverage struct {
	graph framework.Graph
	// roots are what the role's tests run, in lane order, and importers the
	// modules that import each module, among those tests and benchmarks
	// build.
	roots     []string
	importers map[string][]string
}

func newCoverage(graph framework.Graph, lanes []testlane.Lane, build framework.Build) *coverage {
	platform := build.Platform()
	c := &coverage{graph: graph, importers: map[string][]string{}}
	var measured []string
	for _, lane := range lanes {
		if lane.Build.Role != build.Role {
			continue
		}
		if lane.Measure {
			measured = append(measured, lane.Roots()...)
			continue
		}
		for _, root := range lane.Roots() {
			if !slices.Contains(c.roots, root) {
				c.roots = append(c.roots, root)
			}
		}
	}
	for _, name := range graph.Closure(append(measured, c.roots...), platform) {
		for _, edge := range graph.Module(name).Imports {
			if edge.Use == framework.LinkOnly || (len(edge.Platforms) > 0 && !slices.Contains(edge.Platforms, platform)) {
				continue
			}
			c.importers[edge.Name] = append(c.importers[edge.Name], name)
		}
	}
	return c
}

// of returns the roots that cover module: itself when a lane runs it, else
// the suites of its area that import it, else every root that imports it,
// else those that cover what imports it.
func (c *coverage) of(module string) []string {
	seen := map[string]bool{}
	level := []string{module}
	for len(level) > 0 {
		var found, next []string
		for _, name := range level {
			if seen[name] {
				continue
			}
			seen[name] = true
			if slices.Contains(c.roots, name) {
				found = append(found, name)
				continue
			}
			var near, far []string
			for _, importer := range c.importers[name] {
				switch {
				case !slices.Contains(c.roots, importer):
					next = append(next, importer)
				case area(c.graph.Module(importer)) == area(c.graph.Module(name)):
					near = append(near, importer)
				default:
					far = append(far, importer)
				}
			}
			if len(near) == 0 {
				near = far
			}
			found = append(found, near...)
		}
		if len(found) > 0 {
			slices.Sort(found)
			return slices.Compact(found)
		}
		level = next
	}
	return nil
}

// area is the directory that holds a module's sources beside their tests.
func area(module framework.Module) string {
	if module.Package != "" {
		return "package " + module.Package
	}
	for _, category := range []string{"/Sources/", "/Tests/", "/Benchmarks/", "/SanitizerHarnesses/"} {
		if directory, _, ok := strings.Cut(module.Path, category); ok {
			return directory
		}
	}
	return path.Dir(module.Path)
}

// baseline is the file every key reads the declared toolchains from. It is
// no task's source.
const baseline = "collider/roles.json"

// Reached finds the tasks that read edits, directly or through what they
// consume, given every task's derived key in catalog order, and the edits no
// task reads. A removed file is read by whatever reads another file of its
// module.
func Reached(graph framework.Graph, order []string, keys explain.Set, edits []Edit) (map[string]bool, []string, error) {
	edited := map[string]bool{}
	var directories []string
	everything := false
	for _, edit := range edits {
		edited[edit.Path] = true
		everything = everything || edit.Path == baseline
		if edit.Removed {
			for _, module := range Modules(graph, []Edit{edit}) {
				directories = append(directories, module.Path)
			}
		}
	}
	reached, read := map[string]bool{}, map[string]bool{baseline: true}
	for _, name := range order {
		record := keys[name]
		inputs, err := decode(record.Inputs)
		if err != nil {
			return nil, nil, err
		}
		hit := everything
		for _, source := range inputs.Sources {
			if edited[source.Path] {
				hit, read[source.Path] = true, true
			}
			for _, directory := range directories {
				hit = hit || within(source.Path, directory)
			}
		}
		for _, consumed := range record.Reads {
			hit = hit || reached[consumed.Producer]
		}
		if hit {
			reached[name] = true
		}
	}
	var unread []string
	for _, edit := range edits {
		if !read[edit.Path] && !slices.ContainsFunc(directories, func(directory string) bool { return within(edit.Path, directory) }) {
			unread = append(unread, edit.Path)
		}
	}
	return reached, unread, nil
}
