package docc

import (
	"encoding/json"
	"fmt"
	"slices"
	"strings"
)

// The SDK package's dependency edges, as SwiftPM dumps them.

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

type dependency struct {
	Name    string
	Package string
}

// dependencies returns the active edges of a SwiftPM target declaration.
func dependencies(edges []map[string]json.RawMessage, platform string) ([]dependency, error) {
	var dependencies []dependency
	for _, edge := range edges {
		name, pkg, active, err := parseDependency(edge, platform)
		if err != nil {
			return nil, err
		}
		if active {
			dependencies = append(dependencies, dependency{Name: name, Package: pkg})
		}
	}
	return dependencies, nil
}
