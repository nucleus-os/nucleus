// Package skia builds the Skia prebuilt the SDK and runtime link.
package skia

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
)

// Remote is the fork the gitlink pins a commit of. Its bitmeadow branch holds an
// upstream revision and our fixes to it.
const Remote = "https://github.com/bitmeadowhq/skia.git"

// Gitlink is the checkout path that pins the Skia commit.
const Gitlink = "third-party/skia"

// Dependency is one git checkout Skia's DEPS pins.
type Dependency struct {
	Path   string
	Remote string
	Commit string
}

var depsEntry = regexp.MustCompile(`(?m)^  ["']([^"']+)["']\s*:\s*["']((?:https|file)://[^"']+)@([0-9a-f]{40})["']\s*,?\s*$`)

// ParseDEPS reads the literal git dependencies of a Skia DEPS file.
func ParseDEPS(data []byte) ([]Dependency, error) {
	var dependencies []Dependency
	seen := make(map[string]bool)
	for _, match := range depsEntry.FindAllSubmatch(data, -1) {
		dependency := Dependency{Path: string(match[1]), Remote: string(match[2]), Commit: string(match[3])}
		if !filepath.IsLocal(dependency.Path) || seen[dependency.Path] {
			return nil, fmt.Errorf("invalid Skia DEPS path %q", dependency.Path)
		}
		seen[dependency.Path] = true
		dependencies = append(dependencies, dependency)
	}
	if len(dependencies) == 0 {
		return nil, fmt.Errorf("Skia DEPS names no git dependencies")
	}
	slices.SortFunc(dependencies, func(left, right Dependency) int { return strings.Compare(left.Path, right.Path) })
	return dependencies, nil
}

// StageSource writes Skia at commit and the selected DEPS checkouts into a
// new directory. Every selected path must be pinned by DEPS at that commit.
func StageSource(ctx context.Context, commit string, selected []string, destination string) error {
	if err := acquire.ExportCommit(ctx, Remote, commit, destination); err != nil {
		return err
	}
	deps, err := os.ReadFile(filepath.Join(destination, "DEPS"))
	if err != nil {
		return err
	}
	dependencies, err := ParseDEPS(deps)
	if err != nil {
		return err
	}
	pinned := make(map[string]Dependency, len(dependencies))
	for _, dependency := range dependencies {
		pinned[dependency.Path] = dependency
	}
	for _, path := range selected {
		dependency, ok := pinned[path]
		if !ok {
			return fmt.Errorf("Skia %s DEPS does not pin %s", commit, path)
		}
		if err := acquire.ExportCommit(ctx, dependency.Remote, dependency.Commit, filepath.Join(destination, dependency.Path)); err != nil {
			return err
		}
	}
	return nil
}
