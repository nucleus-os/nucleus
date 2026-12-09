package release

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// The package entries that are not targets: the manifest, and the README
// and agent skill a consumer reads.
var documentation = []string{".claude-plugin", "Package.swift", "README.md", "skills"}

// Check evaluates the release manifest with owner's SwiftPM and records the
// paths its targets declare there, each of which the package must carry.
// Given the record of the other role's check, it also requires the package
// to carry nothing beyond what either role declares.
func Check(name, owner, release, other string) task.Task {
	needs := []string{release}
	if other != "" {
		needs = append(needs, other)
	}
	return task.Task{
		Name:    name,
		Role:    owner,
		Needs:   needs,
		Recipe:  recipe,
		Outputs: []string{"targets"},
		Tools:   []string{"swift"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			var err error
			if consumed["release"], err = env.Digest(release, "release"); err != nil || other == "" {
				return identity.Inputs{Consumed: consumed}, err
			}
			consumed["other"], err = env.Digest(other, "targets")
			return identity.Inputs{Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			tree, err := env.Fetch(ctx, release, "release")
			if err != nil {
				return nil, err
			}
			unpacked := filepath.Join(directory, "release")
			if err := archive.Extract(tree, unpacked); err != nil {
				return nil, err
			}
			pkg := filepath.Join(unpacked, PackageDirectory)
			declared, err := declaredPaths(ctx, owner, pkg, directory)
			if err != nil {
				return nil, err
			}
			for _, path := range declared {
				if _, err := os.Stat(filepath.Join(pkg, path)); err != nil {
					return nil, fmt.Errorf("the %s manifest declares %s, which the release does not carry", owner, path)
				}
			}
			if other != "" {
				record, err := env.Fetch(ctx, other, "targets")
				if err != nil {
					return nil, err
				}
				var theirs []string
				data, err := os.ReadFile(record)
				if err == nil {
					err = json.Unmarshal(data, &theirs)
				}
				if err != nil {
					return nil, err
				}
				if err := carriesOnly(pkg, append(slices.Clone(declared), theirs...)); err != nil {
					return nil, err
				}
			}
			output := filepath.Join(directory, "targets.json")
			data, err := json.Marshal(declared)
			if err != nil {
				return nil, err
			}
			return map[string]string{"targets": output}, os.WriteFile(output, data, 0644)
		},
	}
}

// declaredPaths lists the source and local binary paths of the manifest's
// targets as SwiftPM evaluates it on this host.
func declaredPaths(ctx context.Context, owner, pkg, directory string) ([]string, error) {
	swift := "/usr/bin/swift"
	if owner == role.Linux {
		var err error
		if swift, err = exec.LookPath("swift"); err != nil {
			return nil, err
		}
	}
	// SwiftPM's scratch stays out of the package whose entries are checked.
	dump := exec.CommandContext(ctx, swift, "package", "--scratch-path", filepath.Join(directory, "scratch"), "dump-package")
	dump.Dir = pkg
	dump.Env = []string{"PATH=" + filepath.Dir(swift) + ":/usr/bin:/bin", "HOME=" + directory}
	if developer, ok := os.LookupEnv("DEVELOPER_DIR"); ok {
		dump.Env = append(dump.Env, "DEVELOPER_DIR="+developer)
	}
	data, err := dump.Output()
	if err != nil {
		return nil, fmt.Errorf("evaluate the release manifest: %w", err)
	}
	var manifest struct {
		Targets []struct {
			Name string  `json:"name"`
			Type string  `json:"type"`
			Path *string `json:"path"`
			URL  *string `json:"url"`
		} `json:"targets"`
	}
	if err := json.Unmarshal(data, &manifest); err != nil {
		return nil, err
	}
	var paths []string
	for _, target := range manifest.Targets {
		switch {
		case target.Path != nil:
			paths = append(paths, filepath.Clean(*target.Path))
		case target.Type == "binary" && target.URL != nil:
		case target.Type == "binary":
			return nil, fmt.Errorf("binary target %s declares neither a path nor a URL", target.Name)
		default:
			paths = append(paths, filepath.Join("Sources", target.Name))
		}
	}
	slices.Sort(paths)
	return slices.Compact(paths), nil
}

// carriesOnly requires every package entry to be documentation or a path a
// role declares: a top-level entry, or a directory under Sources.
func carriesOnly(pkg string, declared []string) error {
	var undeclared []string
	entries, err := os.ReadDir(pkg)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		name := entry.Name()
		if name == "Sources" || slices.Contains(documentation, name) || slices.Contains(declared, name) {
			continue
		}
		undeclared = append(undeclared, name)
	}
	sources, err := os.ReadDir(filepath.Join(pkg, "Sources"))
	if err != nil {
		return err
	}
	for _, entry := range sources {
		if path := filepath.Join("Sources", entry.Name()); !slices.Contains(declared, path) {
			undeclared = append(undeclared, path)
		}
	}
	if len(undeclared) > 0 {
		return fmt.Errorf("the release carries %s, which no role's manifest declares", strings.Join(undeclared, ", "))
	}
	return nil
}
