// Package webframework builds the portable Swift module closure and browser host.
package webframework

import (
	"fmt"
	"io/fs"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
)

// Use the same portable import closure as wasm.frame. Both Web SDKs
// build the UI additions in the graph's order. Native C++ text, drawing
// and trace inputs are supplied separately by each host recipe.
type Modules struct {
	Graph          framework.Graph
	Frame, UI, App []string
	// GPU is what an application that draws its own content adds.
	GPU []string
}

func Resolve(declared framework.Declarations) Modules {
	// Extend only the Emscripten graph. JavaScriptKit and its executor are
	// supplied by web.javascriptkit, independently of native product declarations.
	declared.Modules = slices.Clone(declared.Modules)
	for i, module := range declared.Modules {
		if native, ok := browserImports[module.Name]; ok {
			declared.Modules[i].Imports = append(slices.Clone(module.Imports), framework.Imports(native...)...)
		}
	}
	declared.Modules = append(declared.Modules,
		framework.Module{Name: "GPUWebGPU", Path: "backends/webgpu/Sources/GPUWebGPU", Imports: framework.Imports("GPUCore"),
			Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}},
		framework.Module{Name: "CompositionWebGPU", Path: "backends/webgpu/Sources/CompositionWebGPU",
			Imports:  framework.Imports("FrameExecution", "BitmeadowGraphics", "RenderModel"),
			Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}},
		framework.Module{Name: "WebImages", Path: "platforms/web/Sources/WebImages", Imports: framework.Imports("BitmeadowUI"),
			Upcoming: []string{"InternalImportsByDefault"}},
		framework.Module{Name: "JavaScriptKit"},
		framework.Module{Name: "JavaScriptEventLoop", Imports: framework.Imports("JavaScriptKit")},
		framework.Module{Name: "WebHost", Path: "platforms/web/Sources/WebHost",
			Imports: framework.Imports("JavaScriptKit", "JavaScriptEventLoop", "BitmeadowApp",
				"AppHostBundle", "RenderModel", "Layers", "RenderHost", "BitmeadowUI")})
	graph, err := framework.NewGraph(declared)
	if err != nil {
		panic(err)
	}
	// The browser recipes compile C libraries themselves.
	swift := func(roots ...string) []string {
		return slices.DeleteFunc(graph.Closure(roots, ""), func(name string) bool {
			return graph.Module(name).Kind == framework.CLibrary
		})
	}
	m := Modules{Graph: graph, Frame: swift("CompositionWebGPU", "BitmeadowRendering", "BitmeadowTextMetrics")}
	built := append(slices.Clone(m.Frame), "BitmeadowUI", "Bitmeadow")
	add := func(roots ...string) []string {
		added := slices.DeleteFunc(swift(roots...), func(name string) bool { return slices.Contains(built, name) })
		built = append(built, added...)
		return added
	}
	m.UI = add("BitmeadowUI", "RenderHost", "AppHostBundle")
	m.App = add("BitmeadowApp")
	m.GPU = add("BitmeadowGPUView")
	return m
}

// browserImports are what modules import in a browser beside what they declare:
// what the public GPU modules stand on, and Tracy, which BitmeadowUI imports
// wherever it finds it.
var browserImports = map[string][]string{
	"BitmeadowUI":      {"Tracy"},
	"BitmeadowGPU":     {"GPUWebGPU"},
	"BitmeadowGPUView": {"WebImages"},
}

// cxxDeclared modules enable C++ interoperability for a native dependency
// the browser build replaces, and compile without it here.
var cxxDeclared = []string{"GPUProfile", "BitmeadowGPU", "BitmeadowGPUView"}

// The C modules BitmeadowUI imports, through one module map.
var cModules = []string{"SecureMemoryC", "ObjectLivenessC"}

// Headers are the include directories a browser consumer of BitmeadowUI reads.
func (m Modules) Headers() []string {
	dirs := []string{m.Trace() + "/include"}
	for _, name := range cModules {
		dirs = append(dirs, m.Path(name)+"/include")
	}
	return dirs
}

// Path is the directory the declarations give a module. The browser builds
// read native owners beside the portable closure: each recipe takes the
// owner's directory from here and selects the files it compiles there.
func (m Modules) Path(name string) string {
	if !m.Graph.Declared(name) {
		panic("the browser build reads undeclared module " + name)
	}
	return m.Graph.Module(name).Path
}

func (m Modules) Sources(root, name string) ([]string, error) {
	module := m.Graph.Module(name)
	if module.Kind != framework.Library || len(module.Exclude)+len(module.SwiftDefines)+len(module.Flags) > 0 || module.Cxx && !slices.Contains(cxxDeclared, name) {
		return nil, fmt.Errorf("review browser compilation of %s after declaration change", name)
	}
	files, err := SwiftFiles(filepath.Join(root, module.Path))
	if err != nil || len(files) == 0 {
		return nil, fmt.Errorf("%s sources: %v", name, err)
	}
	return files, nil
}

// Before are the modules of names that name's compile reads: every module it
// reaches, since a binary module loads what its own imports name.
func (m Modules) Before(name string, names []string) []string {
	return slices.DeleteFunc(m.Graph.Closure([]string{name}, ""), func(reached string) bool {
		return reached == name || !slices.Contains(names, reached)
	})
}

// SwiftFiles lists a module's sources in every directory below it.
func SwiftFiles(dir string) ([]string, error) {
	var files []string
	err := filepath.WalkDir(dir, func(path string, entry fs.DirEntry, err error) error {
		if err == nil && !entry.IsDir() && strings.HasSuffix(path, ".swift") {
			files = append(files, path)
		}
		return err
	})
	return files, err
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
