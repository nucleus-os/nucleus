// Package webframework builds the portable Swift module closure and browser host.
package webframework

import (
	"fmt"
	"path/filepath"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
)

// Use the same portable import closure as wasm.frame. Both trial SDKs
// build the UI additions in the graph's order. Native C++ text, drawing
// and trace inputs are supplied separately by each host recipe.
type Modules struct {
	Graph          framework.Graph
	Frame, UI, App []string
}

func Resolve(declared framework.Declarations) Modules {
	// Extend only the Emscripten graph. JavaScriptKit and its executor are
	// supplied by web.javascriptkit, independently of native product declarations.
	declared.Modules = append(declared.Modules,
		framework.Module{Name: "JavaScriptKit"},
		framework.Module{Name: "JavaScriptEventLoop", Imports: framework.Imports("JavaScriptKit")},
		framework.Module{Name: "NucleusWebHost", Path: "platforms/web/Sources/NucleusWebHost",
			Imports: framework.Imports("JavaScriptKit", "JavaScriptEventLoop", "NucleusApp",
				"NucleusAppHostBundle", "NucleusRenderModel", "NucleusLayers", "NucleusRenderHost", "NucleusUI")})
	graph, err := framework.NewGraph(declared)
	if err != nil {
		panic(err)
	}
	roots := []string{"NucleusFramePlanning", "NucleusRendering", "NucleusTextMetrics"}
	m := Modules{Graph: graph, Frame: graph.Closure(roots, "")}
	for _, name := range graph.Closure([]string{"NucleusUI", "NucleusRenderHost", "NucleusAppHostBundle"}, "") {
		if !slices.Contains(m.Frame, name) && name != "NucleusUI" && name != "NucleusSecureMemoryC" {
			m.UI = append(m.UI, name)
		}
	}
	built := slices.Concat(m.Frame, m.UI, []string{"NucleusUI", "NucleusSecureMemoryC"})
	for _, name := range graph.Closure([]string{"NucleusApp"}, "") {
		if !slices.Contains(built, name) {
			m.App = append(m.App, name)
		}
	}
	return m
}

func (m Modules) Sources(root, name string) ([]string, error) {
	module := m.Graph.Module(name)
	if module.Kind != framework.Library || len(module.Sources)+len(module.Exclude)+len(module.SwiftDefines)+len(module.Flags) > 0 || module.Cxx {
		return nil, fmt.Errorf("review trial compilation of %s after declaration change", name)
	}
	files, err := filepath.Glob(filepath.Join(root, module.Path, "*.swift"))
	if err != nil || len(files) == 0 {
		return nil, fmt.Errorf("%s sources: %v", name, err)
	}
	return files, nil
}

func (m Modules) Arguments(name string) []string {
	module := m.Graph.Module(name)
	args := []string{"-module-name", name, "-emit-module", "-emit-module-path", name + ".swiftmodule", "-o", name + ".o"}
	for _, feature := range module.Upcoming {
		args = append(args, "-enable-upcoming-feature", feature)
	}
	for _, feature := range module.Experimental {
		args = append(args, "-enable-experimental-feature", feature)
	}
	return args
}
