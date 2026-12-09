// Package swifttest runs a test lane of the root Swift package: the named test
// products on one role, against the role's Skia prebuilt.
package swifttest

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpkg"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/swifttest"

// Lane declares one test lane.
type Lane struct {
	Name string
	Role string
	// Products are the test products the lane runs.
	Products []string
	// Manifest is the task that dumps the root package on Role.
	Manifest string
	// Skia is Role's Skia prebuilt task.
	Skia string
	// Tools are Role's declarations the tests need beyond Swift.
	Tools []string
}

// Record is a lane's passing result.
type Record struct {
	Products  []string           `json:"products"`
	Selection task.TestSelection `json:"selection"`
}

// Task runs the lane. Its key covers the sources of exactly the targets its
// test products reach on its role, so an edit elsewhere reuses its record.
func Task(lane Lane) task.Task {
	tools := append([]string{"swift"}, lane.Tools...)
	if lane.Role == role.MacOS {
		tools = append([]string{"xcode"}, lane.Tools...)
	}
	return task.Task{
		Name:    lane.Name,
		Role:    lane.Role,
		Needs:   []string{lane.Manifest, lane.Skia},
		Recipe:  recipe,
		Outputs: []string{"record"},
		Tools:   tools,
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := lane.sources(ctx, env)
			if err != nil {
				return identity.Inputs{}, err
			}
			skia, err := env.Digest(lane.Skia, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			selection, err := json.Marshal(env.Test)
			if err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{
				Arguments: append(slices.Clone(lane.Products), string(selection)),
				Sources:   sources,
				Consumed:  map[string]string{"skia": skia},
			}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			if err := swiftpkg.CheckLocalPackages(ctx, env.Workspace); err != nil {
				return nil, err
			}
			prebuilt, err := env.Fetch(ctx, lane.Skia, "tree")
			if err != nil {
				return nil, err
			}
			// A stable path keeps SwiftPM's incremental build valid across runs.
			digest, err := env.Digest(lane.Skia, "tree")
			if err != nil {
				return nil, err
			}
			skia := filepath.Join(env.Workspace, ".nucleus", "skia", strings.TrimPrefix(digest, "sha256:"))
			if _, err := os.Stat(skia); os.IsNotExist(err) {
				if err := os.MkdirAll(filepath.Dir(skia), 0755); err != nil {
					return nil, err
				}
				staging := skia + ".partial"
				if err := os.RemoveAll(staging); err != nil {
					return nil, err
				}
				if err := archive.Extract(prebuilt, staging); err != nil {
					return nil, err
				}
				if err := os.Rename(staging, skia); err != nil {
					return nil, err
				}
			}
			swift, variables, err := toolchain(lane.Role)
			if err != nil {
				return nil, err
			}
			scratch := filepath.Join(env.Workspace, ".nucleus", "swiftpm", "test-"+lane.Role)
			common := []string{"--package-path", env.Workspace, "--scratch-path", scratch}
			native := []string{
				"-Xcc", "-isystem", "-Xcc", filepath.Join(skia, "include", "skia"),
				"-Xcc", "-isystem", "-Xcc", filepath.Join(skia, "include", "skia", "src"),
				"-Xlinker", "-L" + filepath.Join(skia, "lib"),
			}
			command := func(args ...string) process.Command {
				return process.Command{Path: swift, Args: args, Dir: env.Workspace, Env: variables}
			}
			actions := []task.Action{{
				Name:    lane.Name + ".resolve",
				Command: command(append([]string{"package"}, append(slices.Clone(common), "--only-use-versions-from-resolved-file", "resolve")...)...),
			}}
			previous := lane.Name + ".resolve"
			for _, product := range lane.Products {
				args := append([]string{"test"}, common...)
				args = append(args, "--disable-automatic-resolution", "--test-product", product)
				args = append(args, native...)
				for _, filter := range env.Test.Filters {
					args = append(args, "--filter", filter)
				}
				for _, skip := range env.Test.Skips {
					args = append(args, "--skip", skip)
				}
				step := lane.Name + "." + product
				actions = append(actions, task.Action{Name: step, After: []string{previous}, Exclusive: true, Command: command(args...)})
				previous = step
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			data, err := json.Marshal(Record{Products: lane.Products, Selection: env.Test})
			if err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "record.json")
			return map[string]string{"record": output}, os.WriteFile(output, data, 0644)
		},
	}
}

// sources are the root manifest, its pins, and the directories of every
// target the lane's products reach on its role.
func (lane Lane) sources(ctx context.Context, env *task.Env) ([]identity.Source, error) {
	manifest, err := env.Fetch(ctx, lane.Manifest, "manifest")
	if err != nil {
		return nil, err
	}
	data, err := os.ReadFile(manifest)
	if err != nil {
		return nil, err
	}
	closure, err := swiftpkg.TargetClosure(bytes.NewReader(data), platform(lane.Role), lane.Products)
	if err != nil {
		return nil, err
	}
	paths, err := closure.SourcePaths()
	if err != nil {
		return nil, err
	}
	paths = append(append([]string{"Package.swift", "Package.resolved"}, paths...), swiftpkg.LocalPackages...)
	return identity.GitSources(ctx, env.Workspace, paths)
}

func toolchain(owner string) (string, []string, error) {
	variables := []string{"HOME=" + os.Getenv("HOME")}
	if temporary, ok := os.LookupEnv("TMPDIR"); ok {
		variables = append(variables, "TMPDIR="+temporary)
	}
	if owner == role.MacOS {
		if developer, ok := os.LookupEnv("DEVELOPER_DIR"); ok {
			variables = append(variables, "DEVELOPER_DIR="+developer)
		}
		return "/usr/bin/swift", append(variables, "PATH=/usr/bin:/bin"), nil
	}
	swift, err := exec.LookPath("swift")
	if err != nil {
		return "", nil, err
	}
	return swift, append(variables, "PATH="+filepath.Dir(swift)+":/usr/bin:/bin"), nil
}

// platform is the SwiftPM platform condition name of a role.
func platform(owner string) string {
	if owner == role.MacOS {
		return "macos"
	}
	return "linux"
}
