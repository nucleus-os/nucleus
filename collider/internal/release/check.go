package release

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winroot"
)

// The package entries that are not targets: the manifest, license terms, README
// and agent skill a consumer reads, the headers an application's shaders
// include, and the workflow that has the public samples test each version the
// SDK repository tags.
var documentation = []string{".claude-plugin", ".github", "Package.swift", "README.md", "Shaders", "skills", "LICENSE", "NOTICE", "THIRD-PARTY-NOTICES.txt"}

// Check evaluates a platform's slice with its host's SwiftPM as the release
// declares it, its binary a download, and records the paths its targets
// declare: the slice must carry each of them and nothing beyond them and
// its documentation. The interfaces report measures must break none of the
// role's baselines.
func Check(slice Slice, report task.Task) task.Task {
	name, owner := slice.check(), slice.Owner
	check := task.Task{
		Name:    name,
		Role:    owner,
		Group:   report.Group,
		Needs:   []string{slice.Task, report.Name},
		Recipe:  recipe,
		Outputs: []string{"targets"},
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
			sources, err := identity.GitSources(ctx, env.Workspace, baselines(owner))
			if err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{Consumed: consumed, Sources: sources}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			tree, err := env.Fetch(ctx, slice.Task, "package")
			if err != nil {
				return nil, err
			}
			pkg := filepath.Join(directory, sdkformat.PackageDirectory)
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
			bundles := []string{filepath.Join(pkg, slice.Platform.Bundle)}
			if slice.Platform == sdk.Linux {
				bundles = append(bundles, filepath.Join(pkg, sdk.Slang.Bundle))
			}
			for _, bundle := range bundles {
				if err := os.RemoveAll(bundle); err != nil {
					return nil, err
				}
			}
			tools, err := roleTools(ctx, env, owner, directory)
			if err != nil {
				return nil, err
			}
			declared, err := declaredPaths(tools, pkg, directory)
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
			if err := compare(ctx, env, tools, name, owner, report.Name, directory); err != nil {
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
	if owner == role.Linux {
		return linuxroot.Compile.Reads(check)
	}
	check.Tools = report.Tools
	return check
}

// swiftTools is the role's Swift programs and what they run in: the
// toolchain tree's in a root of the compile environment on Linux, and the
// role's Xcode's under a profile on macOS. Either shows the checkout, where
// the report's products are, to read and the task's directory to write.
type swiftTools struct {
	bin       string
	suffix    string
	variables []string
	root      *process.Root
	// unsandboxed is what SwiftPM takes to evaluate a manifest without a
	// sandbox of its own, which cannot be applied inside a profile.
	unsandboxed []string
}

func roleTools(ctx context.Context, env *task.Env, owner, directory string) (swiftTools, error) {
	if owner == role.Linux {
		root, err := linuxroot.Compile.Root(ctx, env)
		if err != nil {
			return swiftTools{}, err
		}
		root.Read(env.Workspace).Write(directory)
		return swiftTools{bin: linuxroot.SwiftBin, variables: linuxroot.SwiftVariables(), root: root}, nil
	}
	if owner == role.Windows {
		installation, err := winroot.Locate(env.Baseline)
		if err != nil {
			return swiftTools{}, err
		}
		root, variables, err := installation.Action(directory)
		if err != nil {
			return swiftTools{}, err
		}
		root.Read(env.Workspace)
		return swiftTools{bin: filepath.Dir(installation.Tool("swift")), suffix: ".exe", variables: variables, root: root}, nil
	}
	xcode, err := macroot.Role(env.Baseline.MacOS.Xcode)
	if err != nil {
		return swiftTools{}, err
	}
	root, variables, err := xcode.Action(directory)
	if err != nil {
		return swiftTools{}, err
	}
	root.Read(env.Workspace)
	return swiftTools{
		bin: filepath.Join(xcode.Toolchain(), "bin"), variables: variables, root: root,
		unsandboxed: []string{"--disable-sandbox"},
	}, nil
}

// command is one of the role's Swift programs in directory.
func (tools swiftTools) command(tool, directory string, args ...string) process.Command {
	return process.Command{Path: filepath.Join(tools.bin, tool+tools.suffix), Args: args, Dir: directory, Env: tools.variables, Isolated: true, Root: tools.root}
}

// declaredPaths lists the source and local binary paths of the manifest's
// targets as the role's SwiftPM evaluates it.
func declaredPaths(tools swiftTools, pkg, directory string) ([]string, error) {
	// SwiftPM's scratch stays out of the package whose entries are checked.
	args := append([]string{"package"}, tools.unsandboxed...)
	args = append(args, "--scratch-path", filepath.Join(directory, "scratch"), "dump-package")
	dump := tools.command("swift", pkg, args...).Exec()
	var diagnostic bytes.Buffer
	dump.Stderr = &diagnostic
	data, err := dump.Output()
	if err != nil {
		return nil, fmt.Errorf("evaluate the release manifest: %w: %s", err, strings.TrimSpace(diagnostic.String()))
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
			paths = append(paths, filepath.ToSlash(filepath.Clean(*target.Path)))
		case target.Type == "plugin":
			paths = append(paths, "Plugins/"+target.Name)
		case target.Type == "binary" && target.URL != nil:
		case target.Type == "binary":
			return nil, fmt.Errorf("binary target %s declares neither a path nor a URL", target.Name)
		default:
			paths = append(paths, "Sources/"+target.Name)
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
			if path := root + "/" + entry.Name(); !slices.Contains(declared, path) {
				undeclared = append(undeclared, path)
			}
		}
	}
	if len(undeclared) > 0 {
		return fmt.Errorf("the slice carries %s, which its manifest does not declare", strings.Join(undeclared, ", "))
	}
	return nil
}
