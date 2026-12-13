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
	Platform               framework.Platform
	Root                   string
	Modules                []Node
	Products, Validation   []string
	Paths                  map[string][]string
	Compile, Link, Runtime []string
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
	if p != framework.Linux && p != framework.MacOS && p != framework.Android {
		return r, fmt.Errorf("unsupported target %q", p)
	}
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
	}
	if len(r.Products)+len(r.Validation) == 0 {
		return r, fmt.Errorf("no root on %s reaches %s", p, root)
	}
	r.Paths = Paths(g, p, root)
	// Propagate each kind of reach independently, from the consumer
	// toward prerequisites. A helper's dependencies only run with it.
	compile, link := map[string]bool{root: true}, map[string]bool{root: true}
	for _, m := range slices.Backward(g.Modules) {
		if r.Paths[m.Name] == nil {
			continue
		}
		for _, e := range m.Imports {
			if len(e.Platforms) > 0 && !slices.Contains(e.Platforms, p) || g.Module(e.Name).Kind == framework.Executable {
				continue
			}
			if link[m.Name] {
				link[e.Name] = true
			}
			if compile[m.Name] && e.Use != framework.LinkOnly {
				compile[e.Name] = true
			}
		}
	}
	for _, m := range g.Modules {
		if r.Paths[m.Name] == nil {
			continue
		}
		r.Modules = append(r.Modules, node(g, p, m))
		if m.Name == root {
			continue
		}
		if compile[m.Name] {
			r.Compile = append(r.Compile, m.Name)
		}
		if link[m.Name] {
			r.Link = append(r.Link, m.Name)
		}
		if m.Kind == framework.Executable {
			r.Runtime = append(r.Runtime, m.Name)
		}
	}
	return r, nil
}
