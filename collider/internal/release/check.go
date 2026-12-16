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
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// The package entries that are not targets: the manifest, license terms, README
// and agent skill a consumer reads, and the workflow that has the public
// samples test each version the SDK repository tags.
var documentation = []string{".claude-plugin", ".github", "abi", "Package.swift", "README.md", "skills", "LICENSE", "NOTICE", "THIRD-PARTY-NOTICES.txt"}

// Check evaluates a platform's slice with its host's SwiftPM as the release
// declares it, its binary a download, and records the paths its targets
// declare: the slice must carry each of them and nothing beyond them and
// its documentation.
func Check(slice Slice, report task.Task) task.Task {
	name, owner := slice.check(), slice.Owner
	return task.Task{
		Name:    name,
		Role:    owner,
		Group:   report.Group,
		Needs:   []string{slice.Task, report.Name},
		Recipe:  recipe,
		Outputs: []string{"targets"},
		Tools:   report.Tools,
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			var err error
			for _, slot := range []string{"package", "section"} {
				if consumed[slot], err = env.Digest(slice.Task, slot); err != nil {
					return identity.Inputs{}, err
				}
			}
			for _, mode := range contracts {
				if consumed[mode], err = env.Digest(report.Name, mode); err != nil {
					return identity.Inputs{}, err
				}
			}
			return identity.Inputs{Consumed: consumed}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			tree, err := env.Fetch(ctx, slice.Task, "package")
			if err != nil {
				return nil, err
			}
			pkg := filepath.Join(directory, PackageDirectory)
			if err := archive.Extract(tree, pkg); err != nil {
				return nil, err
			}
			section, err := env.Fetch(ctx, slice.Task, "section")
			if err != nil {
				return nil, err
			}
			text, err := os.ReadFile(section)
			if err != nil {
				return nil, err
			}
			manifest := sdk.Manifest([]sdk.Part{{OS: slice.Platform.OS, Section: string(text)}})
			if err := os.WriteFile(filepath.Join(pkg, "Package.swift"), []byte(manifest), 0644); err != nil {
				return nil, err
			}
			bundles, err := filepath.Glob(filepath.Join(pkg, "*.xcframework"))
			if err != nil {
				return nil, err
			}
			if slice.Platform == sdk.Linux {
				bundles = append(bundles, filepath.Join(pkg, slice.Platform.Bundle), filepath.Join(pkg, sdk.Slang.Bundle))
			}
			for _, bundle := range bundles {
				if err := os.RemoveAll(bundle); err != nil {
					return nil, err
				}
			}
			declared, err := declaredPaths(ctx, owner, pkg, directory)
			if err != nil {
				return nil, err
			}
			for _, path := range declared {
				if _, err := os.Stat(filepath.Join(pkg, path)); err != nil {
					return nil, fmt.Errorf("the %s manifest declares %s, which the release does not carry", owner, path)
				}
			}
			if err := carriesOnly(pkg, declared); err != nil {
				return nil, err
			}
			if err := compare(ctx, env, name, owner, report.Name, pkg, directory); err != nil {
				return nil, err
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
		toolchain, err := role.FindLinuxToolchain(ctx)
		if err != nil {
			return nil, err
		}
		swift = toolchain.Swift()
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
		case target.Type == "plugin":
			paths = append(paths, filepath.Join("Plugins", target.Name))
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
		if name == "Sources" || name == "Plugins" || slices.Contains(documentation, name) || slices.Contains(declared, name) {
			continue
		}
		undeclared = append(undeclared, name)
	}
	for _, root := range []string{"Sources", "Plugins"} {
		sources, err := os.ReadDir(filepath.Join(pkg, root))
		if err != nil && !os.IsNotExist(err) {
			return err
		}
		for _, entry := range sources {
			if path := filepath.Join(root, entry.Name()); !slices.Contains(declared, path) {
				undeclared = append(undeclared, path)
			}
		}
	}
	if len(undeclared) > 0 {
		return fmt.Errorf("the slice carries %s, which its manifest does not declare", strings.Join(undeclared, ", "))
	}
	return nil
}
