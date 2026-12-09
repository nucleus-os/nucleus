// Package swiftpkg reads the declarations SwiftPM dumps for a package.
package swiftpkg

import (
	"encoding/json"
	"fmt"
	"io"
	"slices"
	"strings"
)

type Closure struct {
	Targets  map[string]json.RawMessage `json:"targets"`
	Packages []string                   `json:"packages"`
}

type target struct {
	Name         string                       `json:"name"`
	Dependencies []map[string]json.RawMessage `json:"dependencies"`
}

// ResolveClosure selects the targets and external packages reached by products
// on one platform. It retains the entire selected target declaration so a
// setting or resource change participates in downstream task identity.
func ResolveClosure(reader io.Reader, platform string, products []string) (Closure, error) {
	type product struct {
		Name    string   `json:"name"`
		Targets []string `json:"targets"`
	}
	var manifest struct {
		Products []product         `json:"products"`
		Targets  []json.RawMessage `json:"targets"`
	}
	if err := json.NewDecoder(reader).Decode(&manifest); err != nil {
		return Closure{}, err
	}
	byName := make(map[string]target, len(manifest.Targets))
	raw := make(map[string]json.RawMessage, len(manifest.Targets))
	for _, declaration := range manifest.Targets {
		var parsed target
		if err := json.Unmarshal(declaration, &parsed); err != nil {
			return Closure{}, err
		}
		if parsed.Name == "" || raw[parsed.Name] != nil {
			return Closure{}, fmt.Errorf("empty or duplicate Swift target %q", parsed.Name)
		}
		byName[parsed.Name], raw[parsed.Name] = parsed, declaration
	}
	var pending []string
	for _, name := range products {
		index := slices.IndexFunc(manifest.Products, func(candidate product) bool { return candidate.Name == name })
		if index < 0 {
			return Closure{}, fmt.Errorf("Swift manifest has no product %q", name)
		}
		pending = append(pending, manifest.Products[index].Targets...)
	}

	result := Closure{Targets: make(map[string]json.RawMessage), Packages: []string{}}
	packages := make(map[string]bool)
	for len(pending) != 0 {
		name := pending[len(pending)-1]
		pending = pending[:len(pending)-1]
		if result.Targets[name] != nil {
			continue
		}
		declaration, ok := byName[name]
		if !ok {
			return Closure{}, fmt.Errorf("Swift manifest has no target %q", name)
		}
		result.Targets[name] = raw[name]
		dependencies, err := Dependencies(declaration.Dependencies, platform)
		if err != nil {
			return Closure{}, fmt.Errorf("target %s: %w", name, err)
		}
		for _, dependency := range dependencies {
			if dependency.Package == "" {
				pending = append(pending, dependency.Name)
			} else {
				packages[dependency.Package] = true
			}
		}
	}
	for name := range packages {
		result.Packages = append(result.Packages, name)
	}
	slices.Sort(result.Packages)
	return result, nil
}

func parseDependency(edge map[string]json.RawMessage, platform string) (name, pkg string, active bool, err error) {
	if len(edge) != 1 {
		return "", "", false, fmt.Errorf("invalid Swift target dependency")
	}
	for kind, value := range edge {
		var fields []json.RawMessage
		if err := json.Unmarshal(value, &fields); err != nil {
			return "", "", false, err
		}
		condition := 1
		switch kind {
		case "target", "byName":
		case "product":
			condition = 3
		default:
			return "", "", false, fmt.Errorf("unsupported Swift dependency kind %q", kind)
		}
		if len(fields) != condition+1 {
			return "", "", false, fmt.Errorf("invalid %s dependency", kind)
		}
		if err := json.Unmarshal(fields[0], &name); err != nil || name == "" {
			return "", "", false, fmt.Errorf("invalid %s dependency name", kind)
		}
		if kind == "product" {
			if err := json.Unmarshal(fields[1], &pkg); err != nil || pkg == "" {
				return "", "", false, fmt.Errorf("product %s lacks an explicit package identity", name)
			}
			pkg = strings.ToLower(pkg)
		}
		var restrictions struct {
			Platforms []string `json:"platformNames"`
		}
		if err := json.Unmarshal(fields[condition], &restrictions); err != nil {
			return "", "", false, err
		}
		return name, pkg, len(restrictions.Platforms) == 0 || slices.Contains(restrictions.Platforms, platform), nil
	}
	return "", "", false, fmt.Errorf("empty Swift target dependency")
}

type Dependency struct {
	Name    string
	Package string
}

// Dependencies returns the active edges of a SwiftPM target declaration.
func Dependencies(edges []map[string]json.RawMessage, platform string) ([]Dependency, error) {
	var dependencies []Dependency
	for _, edge := range edges {
		name, pkg, active, err := parseDependency(edge, platform)
		if err != nil {
			return nil, err
		}
		if active {
			dependencies = append(dependencies, Dependency{Name: name, Package: pkg})
		}
	}
	return dependencies, nil
}
