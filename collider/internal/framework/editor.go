package framework

import (
	"context"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// EditorModules are the modules an editor works in on this build's
// platform: every module with sources of its own.
func (build Build) EditorModules() []Module {
	present := build.Graph.Present(build.platform())
	var modules []Module
	for _, module := range build.Graph.Modules {
		if present[module.Name] && module.Kind != SystemLibrary && module.Package == "" {
			modules = append(modules, module)
		}
	}
	return modules
}

// EditorDependencies are the modules whose imports the module's sources
// read, in the editor's sense: its direct and transitive imports.
func (build Build) EditorDependencies(module Module) []string {
	return build.dependencies(module)
}

// EditorNeeds are the tasks an editor resolves before analyzing module's
// sources: its dependencies' compiles and what they read.
func (build Build) EditorNeeds(module Module) []string {
	return build.compilation(module).needs()
}

// EditorSources are module's source files, absolute.
func (build Build) EditorSources(workspace string, module Module) ([]string, error) {
	return build.compilation(module).sourceFiles(filepath.Join(workspace, module.Path), ".swift", ".c", ".cpp", ".cc", ".m", ".mm", ".h", ".hpp")
}

// EditorArguments are the compiler arguments an editor analyzes module's
// sources with: what its compile passes, without outputs, against its
// dependencies' binary modules extracted under directory. Swift sources
// share one argument list, which names every source of the module; each C
// or C++ source gets the module's clang flags and its own path.
func (build Build) EditorArguments(ctx context.Context, env *task.Env, module Module, directory string) (swift []string, clang map[string][]string, err error) {
	chain, err := newToolchain(ctx, build.Role, env.Workspace)
	if err != nil {
		return nil, nil, err
	}
	if err := os.RemoveAll(directory); err != nil {
		return nil, nil, err
	}
	root := filepath.Join(env.Workspace, module.Path)
	c := build.compilation(module)
	paths, err := search(ctx, env, c.loaded(), directory)
	if err != nil {
		return nil, nil, err
	}
	// An editor also shows where a dependency declares what the cursor is
	// on, which its binary module finds beside itself.
	for _, dependency := range c.Dependencies {
		if dependency.Kind != Library {
			continue
		}
		producer := c.compileTask(dependency.Module)
		locations, err := env.Fetch(ctx, producer, "locations")
		if err != nil {
			return nil, nil, err
		}
		extracted := filepath.Join(directory, "locations", producer)
		if err := os.MkdirAll(filepath.Dir(extracted), 0755); err != nil {
			return nil, nil, err
		}
		if err := archive.Extract(locations, extracted); err != nil {
			return nil, nil, err
		}
		if err := os.CopyFS(filepath.Join(directory, "imports", producer), os.DirFS(extracted)); err != nil {
			return nil, nil, err
		}
	}
	files, err := c.sourceFiles(root, ".swift")
	if err != nil {
		return nil, nil, err
	}
	if len(files) > 0 {
		testing, err := importsTesting(files)
		if err != nil {
			return nil, nil, err
		}
		swift = []string{"-module-name", strings.ReplaceAll(module.Name, "-", "_"), "-parse-as-library",
			"-module-cache-path", filepath.Join(directory, "module-cache")}
		swift = append(swift, chain.swiftTarget...)
		swift = append(swift, c.swiftFlags(env.Workspace)...)
		if module.Kind == Library && module.Package == "" {
			swift = append(swift, "-enable-library-evolution")
		}
		if testing {
			swift = append(swift, chain.testing...)
		}
		importer, err := c.clangImporter(ctx, chain, env)
		if err != nil {
			return nil, nil, err
		}
		swift = append(swift, importer...)
		for _, path := range paths {
			swift = append(swift, "-I", path)
		}
		swift = append(swift, files...)
	}
	sources, err := c.sourceFiles(root, ".c", ".cpp", ".cc", ".m", ".mm")
	if err != nil || len(sources) == 0 {
		return swift, nil, err
	}
	flags, err := c.cFlags(ctx, env, chain, root, paths)
	if err != nil {
		return nil, nil, err
	}
	clang = map[string][]string{}
	for _, source := range sources {
		args := slices.Clone(flags)
		if ext := filepath.Ext(source); ext == ".cpp" || ext == ".cc" || ext == ".mm" {
			args = append([]string{"-x", "c++", "-std=c++20"}, args...)
		}
		clang[source] = append(args, source)
	}
	return swift, clang, nil
}

// Toolchain returns the Swift toolchain this build compiles with, as
// SourceKit-LSP registers it: Xcode's .xctoolchain, which holds usr/bin, on
// macOS; on Linux, the bin directory SourceKit-LSP itself runs from.
func (build Build) Toolchain(ctx context.Context, workspace string) (string, error) {
	chain, err := newToolchain(ctx, build.Role, workspace)
	if err != nil {
		return "", err
	}
	if chain.platform == Linux {
		return filepath.Dir(chain.swiftc), nil
	}
	return filepath.Dir(filepath.Dir(filepath.Dir(chain.swiftc))), nil
}
