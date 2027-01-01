package identity

import (
	"context"
	"fmt"
	"go/ast"
	"go/build"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

// Module is the Collider module path. Recipe packages live beneath it.
const Module = "github.com/bitmeadowhq/bitmeadow/collider"

// deliveries are the packages that deliver a recipe's pinned inputs and
// store them in the account cache. Every byte they hand a recipe is fixed
// by a pin the recipe's key already holds, a commit hash or a SHA-256, and
// checked against it, so how they fetch, cache, or lease cannot change an
// output, and they are not part of a recipe's identity. They must deliver
// exactly the pinned bytes; their tests hold them to it.
var deliveries = []string{Module + "/internal/acquire", Module + "/internal/cache"}

// contracts are the packages that declare what the planner gives a recipe:
// types, fields, and constants, with no code that runs, so they cannot change
// an output, and they are not part of a recipe's identity. The planner that
// implements them is outside every recipe's identity already. The walk
// refuses a contract package that holds a function body, since that code
// would then change outputs unkeyed.
var contracts = []string{Module + "/internal/task"}

// layout is the package that names the checkout directories in which the
// planner gives a run its paths: where it executes, and where the trees it
// reads are extracted. A compiler writes the paths it was given into what
// it produces, so those names can change an output, and the package is part
// of every recipe's identity though no recipe imports it. The product store
// outlives a Collider: without this, a product built under other names
// would keep its key and no longer be what the task writes.
const layout = Module + "/internal/layout"

// System is the operating system and architecture a recipe runs on, by Go's
// names. The zero System is any of them.
type System struct{ OS, Arch string }

// builds reports whether Go compiles the file name of directory into a
// program for the system. A file it leaves out runs no code there.
func (system System) builds(directory, name string) (bool, error) {
	if system == (System{}) {
		return true, nil
	}
	// The release tags are those of the Go that built this Collider, which
	// the checkout pins and every key names.
	target := build.Default
	target.GOOS, target.GOARCH, target.CgoEnabled, target.BuildTags, target.ToolTags = system.OS, system.Arch, false, nil, nil
	return target.MatchFile(directory, name)
}

// RecipeSources returns the Git sources of a recipe that runs on system: the
// non-test Go files of its package and of every module package it imports,
// directly or transitively, short of the delivery packages, and of the layout
// package. Package boundaries are responsibility boundaries, so other code a
// recipe does not import cannot change its key, and neither can a file that
// Go builds for other systems alone. A recipe that imports a third-party
// module also reads go.sum, which pins that module's bytes.
func RecipeSources(ctx context.Context, root, pkg string, system System) ([]Source, error) {
	files, external, err := recipeFiles(root, pkg, system)
	if err != nil {
		return nil, err
	}
	if external {
		files = append(files, "collider/go.sum")
	}
	return GitSources(ctx, root, files)
}

func recipeFiles(root, pkg string, system System) ([]string, bool, error) {
	seen, checked := map[string]bool{}, map[string]bool{}
	pending := []string{pkg, layout}
	var files []string
	external := false
	for len(pending) > 0 {
		current := pending[len(pending)-1]
		pending = pending[:len(pending)-1]
		if seen[current] {
			continue
		}
		seen[current] = true
		relative, ok := strings.CutPrefix(current, Module+"/")
		if !ok {
			return nil, false, fmt.Errorf("recipe package %s is outside %s", current, Module)
		}
		directory := filepath.Join("collider", filepath.FromSlash(relative))
		entries, err := os.ReadDir(filepath.Join(root, directory))
		if err != nil {
			return nil, false, fmt.Errorf("read recipe package %s: %w", current, err)
		}
		found := false
		for _, entry := range entries {
			name := entry.Name()
			if entry.IsDir() || filepath.Ext(name) != ".go" || strings.HasSuffix(name, "_test.go") {
				continue
			}
			found = true
			built, err := system.builds(filepath.Join(root, directory), name)
			if err != nil {
				return nil, false, fmt.Errorf("read recipe package %s: %w", current, err)
			}
			if !built {
				continue
			}
			path := filepath.Join(directory, name)
			files = append(files, filepath.ToSlash(path))
			parsed, err := parser.ParseFile(token.NewFileSet(), filepath.Join(root, path), nil, parser.ImportsOnly)
			if err != nil {
				return nil, false, err
			}
			for _, spec := range parsed.Imports {
				imported, err := strconv.Unquote(spec.Path.Value)
				if err != nil {
					return nil, false, err
				}
				switch {
				case slices.Contains(deliveries, imported):
				case slices.Contains(contracts, imported):
					if !checked[imported] {
						if err := declarationsOnly(root, imported); err != nil {
							return nil, false, err
						}
						checked[imported] = true
					}
				case strings.HasPrefix(imported, Module+"/"):
					pending = append(pending, imported)
				case strings.Contains(strings.SplitN(imported, "/", 2)[0], "."):
					external = true
				}
			}
		}
		if !found {
			return nil, false, fmt.Errorf("recipe package %s has no Go files", current)
		}
	}
	slices.Sort(files)
	return files, external, nil
}

// declarationsOnly fails if the contract package pkg holds code that runs: a
// function body, or a function literal.
func declarationsOnly(root, pkg string) error {
	relative := strings.TrimPrefix(pkg, Module+"/")
	directory := filepath.Join(root, "collider", filepath.FromSlash(relative))
	entries, err := os.ReadDir(directory)
	if err != nil {
		return fmt.Errorf("read contract package %s: %w", pkg, err)
	}
	for _, entry := range entries {
		name := entry.Name()
		if entry.IsDir() || filepath.Ext(name) != ".go" || strings.HasSuffix(name, "_test.go") {
			continue
		}
		files := token.NewFileSet()
		parsed, err := parser.ParseFile(files, filepath.Join(directory, name), nil, 0)
		if err != nil {
			return err
		}
		var code token.Pos
		ast.Inspect(parsed, func(node ast.Node) bool {
			switch node := node.(type) {
			case *ast.FuncDecl:
				if node.Body != nil && code == token.NoPos {
					code = node.Pos()
				}
			case *ast.FuncLit:
				if code == token.NoPos {
					code = node.Pos()
				}
			}
			return code == token.NoPos
		})
		if code != token.NoPos {
			return fmt.Errorf("%s holds code at %s, so it cannot stay outside recipe identity: move the code to a package recipes import, or to the planner", pkg, files.Position(code))
		}
	}
	return nil
}
