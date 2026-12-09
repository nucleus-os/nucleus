package identity

import (
	"context"
	"fmt"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

// Module is the Collider module path. Recipe packages live beneath it.
const Module = "github.com/nucleus-os/nucleus/collider"

// deliveries are the packages that deliver a recipe's pinned inputs and
// store them in the account cache. Every byte they hand a recipe is fixed
// by a pin the recipe's key already holds, a commit hash or a SHA-256, and
// checked against it, so how they fetch, cache, or lease cannot change an
// output, and they are not part of a recipe's identity. They must deliver
// exactly the pinned bytes; their tests hold them to it.
var deliveries = []string{Module + "/internal/acquire", Module + "/internal/cache"}

// RecipeSources returns the Git sources of a recipe: the non-test Go files of
// its package and of every module package it imports, directly or
// transitively, short of the delivery packages. Package boundaries are
// responsibility boundaries, so code a recipe does not import cannot change
// its key. A recipe that imports a third-party module also reads go.sum,
// which pins that module's bytes.
func RecipeSources(ctx context.Context, root, pkg string) ([]Source, error) {
	files, external, err := recipeFiles(root, pkg)
	if err != nil {
		return nil, err
	}
	if external {
		files = append(files, "collider/go.sum")
	}
	return GitSources(ctx, root, files)
}

func recipeFiles(root, pkg string) ([]string, bool, error) {
	seen := map[string]bool{}
	pending := []string{pkg}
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
