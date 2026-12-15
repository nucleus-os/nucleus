package webtrial

import (
	"path/filepath"
	"slices"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
	declarations "github.com/nucleus-os/nucleus/collider/internal/modules"
)

// Use the same portable import closure as wasm.frame. Both trial SDKs
// build the UI additions in the graph's order. Native C++ text, drawing
// and trace inputs are supplied separately by each host recipe.
type trialModules struct {
	graph          framework.Graph
	frame, ui, app []string
}

func resolveModules(t *testing.T) trialModules {
	t.Helper()
	// Extend only the Emscripten graph. JavaScriptKit and its executor are
	// supplied by web.javascriptkit, independently of native product declarations.
	declared := declarations.Declared()
	declared.Modules = append(declared.Modules,
		framework.Module{Name: "JavaScriptKit"},
		framework.Module{Name: "JavaScriptEventLoop", Imports: framework.Imports("JavaScriptKit")},
		framework.Module{Name: "NucleusWebHost", Path: "platforms/web/Sources/NucleusWebHost",
			Imports: framework.Imports("JavaScriptKit", "JavaScriptEventLoop", "NucleusApp",
				"NucleusAppHostBundle", "NucleusRenderModel", "NucleusLayers", "NucleusRenderHost", "NucleusUI")})
	graph, err := framework.NewGraph(declared)
	if err != nil {
		t.Fatal(err)
	}
	roots := []string{"FramePlanning", "NucleusRendering", "NucleusTextMetrics"}
	m := trialModules{graph: graph, frame: graph.Closure(roots, "")}
	for _, name := range graph.Closure([]string{"NucleusUI", "RenderHost", "AppHostBundle"}, "") {
		if !slices.Contains(m.frame, name) && name != "NucleusUI" && name != "SecureMemoryC" {
			m.ui = append(m.ui, name)
		}
	}
	built := slices.Concat(m.frame, m.ui, []string{"NucleusUI", "SecureMemoryC"})
	for _, name := range graph.Closure([]string{"NucleusApp"}, "") {
		if !slices.Contains(built, name) {
			m.app = append(m.app, name)
		}
	}
	return m
}

func (m trialModules) sources(t *testing.T, root, name string) []string {
	t.Helper()
	module := m.graph.Module(name)
	if module.Kind != framework.Library || len(module.Sources)+len(module.Exclude)+len(module.SwiftDefines)+len(module.Flags) > 0 || module.Cxx {
		t.Fatalf("review trial compilation of %s after declaration change", name)
	}
	files, err := filepath.Glob(filepath.Join(root, module.Path, "*.swift"))
	if err != nil || len(files) == 0 {
		t.Fatalf("%s sources: %v", name, err)
	}
	return files
}

func (m trialModules) arguments(name string) []string {
	module := m.graph.Module(name)
	args := []string{"-module-name", name, "-emit-module", "-emit-module-path", name + ".swiftmodule", "-o", name + ".o"}
	for _, feature := range module.Upcoming {
		args = append(args, "-enable-upcoming-feature", feature)
	}
	for _, feature := range module.Experimental {
		args = append(args, "-enable-experimental-feature", feature)
	}
	return args
}

func TestTrialModules(t *testing.T) {
	m := resolveModules(t)
	built := map[string]bool{"SecureMemoryC": true}
	for _, name := range slices.Concat(m.frame, m.ui, []string{"NucleusUI"}, m.app,
		[]string{"JavaScriptKit", "JavaScriptEventLoop", "NucleusWebHost"}) {
		if built[name] {
			t.Fatal("duplicate compilation", name)
		}
		for _, dep := range m.graph.Closure([]string{name}, "") {
			if dep != name && !built[dep] {
				t.Fatal(name, "before", dep)
			}
		}
		built[name] = true
	}
}
