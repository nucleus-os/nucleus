package modules

import (
	"fmt"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
)

// Edge records the reason for access. A runtime helper contributes no
// compile or link input to its caller. A shared unit contributes a load
// without granting access to any of its other members' interfaces.
type Edge struct {
	Name      string
	Use       string
	Migration *Migration `json:",omitempty"`
}

type Node struct {
	Name, Domain, Owner string
	Public              bool
	Native              bool
	Unit                string   `json:",omitempty"`
	Link                []string `json:",omitempty"`
	Direct              []Edge
}

type Report struct {
	Platform             framework.Platform
	Root                 string
	Modules              []Node
	Products, Validation []string
	Paths                map[string][]string
}

func node(g framework.Graph, p framework.Platform, m framework.Module) Node {
	n := Node{Name: m.Name, Domain: Domain(m), Owner: m.Path, Public: m.Public, Unit: m.Unit,
		Native: m.Kind == framework.CLibrary || m.Kind == framework.SystemLibrary || m.Skia || m.PkgConfig != ""}
	for _, link := range m.Link {
		if len(link.Platforms) == 0 || slices.Contains(link.Platforms, p) {
			n.Link = append(n.Link, link.Values...)
		}
	}
	for _, e := range m.Imports {
		if len(e.Platforms) > 0 && !slices.Contains(e.Platforms, p) {
			continue
		}
		edge := Edge{Name: e.Name, Use: string(e.Use)}
		if g.Module(e.Name).Kind == framework.Executable {
			edge.Use = "runtime"
		}
		if edge.Use == "" {
			edge.Use = "import"
		}
		for i, x := range migrations {
			if m.Name == x.From && e.Name == x.To {
				edge.Migration = &migrations[i]
			}
		}
		n.Direct = append(n.Direct, edge)
	}
	return n
}

// Describe reports only roots and dependencies on the selected target.
// Validation roots denote declared reach, independent of runnable lanes.
func Describe(g framework.Graph, p framework.Platform, root string) (Report, error) {
	r := Report{Platform: p, Root: root}
	reached := map[string]bool{}
	for _, candidate := range Roots(g, p) {
		names := g.Closure([]string{candidate}, p)
		if !slices.Contains(names, root) {
			continue
		}
		if Domain(g.Module(candidate)) == "validation" {
			r.Validation = append(r.Validation, candidate)
		} else {
			r.Products = append(r.Products, candidate)
		}
		for _, n := range names {
			reached[n] = true
		}
	}
	if !reached[root] {
		return r, fmt.Errorf("no root on %s reaches %s", p, root)
	}
	r.Paths = Paths(g, p, root)
	for _, m := range g.Modules {
		if r.Paths[m.Name] != nil {
			r.Modules = append(r.Modules, node(g, p, m))
		}
	}
	return r, nil
}
