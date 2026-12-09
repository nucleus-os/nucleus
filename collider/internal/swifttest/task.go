// Package swifttest runs a test lane of the root Swift package: the named test
// products on one role, against the role's Skia prebuilt.
package swifttest

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/skiainclude"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpkg"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/swifttest"

// Lane declares one test lane.
type Lane struct {
	Name string
	Role string
	// Products are the test products the lane runs. Empty means every test
	// target of the role's manifest except Exclude.
	Products []string
	Exclude  []string
	// Selection narrows the lane itself; a run's selection adds to it.
	Selection task.TestSelection
	// Libraries names a task whose tree's lib directory the test process
	// loads before the system's.
	Libraries string
	// RenderNode passes the tests a readable and writable DRM render node,
	// NUCLEUS_TEST_DRM_RENDER_NODE's or the first under /dev/dri. The node is
	// hardware, not an input: the lane fails without one.
	RenderNode bool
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
		Needs:   lane.needs(),
		Recipe:  recipe,
		Outputs: []string{"record"},
		Tools:   tools,
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			products, closure, err := lane.resolve(ctx, env)
			if err != nil {
				return identity.Inputs{}, err
			}
			sources, err := lane.sources(ctx, env, closure)
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed := map[string]string{}
			if consumed["skia"], err = env.Digest(lane.Skia, "tree"); err != nil {
				return identity.Inputs{}, err
			}
			if lane.Libraries != "" {
				if consumed["libraries"], err = env.Digest(lane.Libraries, "tree"); err != nil {
					return identity.Inputs{}, err
				}
			}
			selection, err := json.Marshal(lane.selection(env))
			if err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{
				Arguments: append(products, string(selection)),
				Sources:   sources,
				Consumed:  consumed,
			}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			if err := swiftpkg.CheckLocalPackages(ctx, env.Workspace); err != nil {
				return nil, err
			}
			products, _, err := lane.resolve(ctx, env)
			if err != nil {
				return nil, err
			}
			skia, err := env.Tree(ctx, lane.Skia)
			if err != nil {
				return nil, err
			}
			swift, variables, err := toolchain(lane.Role)
			if err != nil {
				return nil, err
			}
			if lane.Role == role.Linux {
				// The compositor's system libraries resolve through the
				// checkout's pkg-config aggregates.
				variables = append(variables, "PKG_CONFIG_PATH="+filepath.Join(env.Workspace, "swift-sdk", "pkgconfig"))
			}
			testVariables := variables
			if lane.RenderNode {
				node, err := renderNode()
				if err != nil {
					return nil, err
				}
				testVariables = append(slices.Clone(testVariables), "NUCLEUS_TEST_DRM_RENDER_NODE="+node)
			}
			if lane.Libraries != "" {
				libraries, err := env.Tree(ctx, lane.Libraries)
				if err != nil {
					return nil, err
				}
				// The Swift runtime stays ahead of the system's, as the test
				// binaries' run paths would place it.
				runtime := filepath.Join(filepath.Dir(filepath.Dir(swift)), "lib", "swift", "linux")
				testVariables = append(slices.Clone(testVariables), "LD_LIBRARY_PATH="+filepath.Join(libraries, "lib")+":"+runtime)
			}
			scratch := filepath.Join(env.Workspace, ".nucleus", "swiftpm", "test-"+lane.Role)
			common := []string{"--package-path", env.Workspace, "--scratch-path", scratch}
			native := append(skiainclude.Flags(skia), "-Xlinker", "-L"+filepath.Join(skia, "lib"))
			if lane.Role == role.Linux {
				// C and C++ targets import <swift/bridging>, which ships in the
				// toolchain rather than on the system include path.
				include := filepath.Join(filepath.Dir(filepath.Dir(swift)), "include")
				native = append(native, "-Xcc", "-I"+include, "-Xcxx", "-I"+include)
			}
			// Resolution reaches the network; building and testing stay offline.
			actions := []task.Action{{
				Name: lane.Name + ".resolve",
				Command: process.Command{
					Path: swift, Dir: env.Workspace, Env: variables,
					Args: append([]string{"package"}, append(slices.Clone(common), "--only-use-versions-from-resolved-file", "resolve")...),
				},
			}}
			selection := lane.selection(env)
			previous := lane.Name + ".resolve"
			for _, product := range products {
				args := append([]string{"test"}, common...)
				args = append(args, "--disable-automatic-resolution", "--test-product", product)
				args = append(args, native...)
				for _, filter := range selection.Filters {
					args = append(args, "--filter", filter)
				}
				for _, skip := range selection.Skips {
					args = append(args, "--skip", skip)
				}
				step := lane.Name + "." + product
				if lane.Role == role.Linux {
					// SwiftPM 6.4's swift-build backend builds only a test
					// product's own target for --test-product, not the separate
					// <product>-test-runner target the test process is on Linux.
					runner := append([]string{"build"}, common...)
					runner = append(runner, "--disable-automatic-resolution", "--target", product+"-test-runner")
					runner = append(runner, native...)
					actions = append(actions, task.Action{
						Name: step + ".runner", After: []string{previous}, Exclusive: true,
						Command: process.Command{Path: swift, Args: runner, Dir: env.Workspace, Env: testVariables, Isolated: true},
					})
					previous = step + ".runner"
				}
				actions = append(actions, task.Action{
					Name: step, After: []string{previous}, Exclusive: true,
					Command: process.Command{Path: swift, Args: args, Dir: env.Workspace, Env: testVariables, Isolated: lane.Role == role.Linux},
				})
				previous = step
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, withProducts(err, scratch)
			}
			data, err := json.Marshal(Record{Products: products, Selection: selection})
			if err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "record.json")
			return map[string]string{"record": output}, os.WriteFile(output, data, 0644)
		},
	}
}

func (lane Lane) needs() []string {
	needs := []string{lane.Manifest, lane.Skia}
	if lane.Libraries != "" {
		needs = append(needs, lane.Libraries)
	}
	return needs
}

// selection is the lane's own selection with the run's added.
func (lane Lane) selection(env *task.Env) task.TestSelection {
	return task.TestSelection{
		Filters: append(slices.Clone(lane.Selection.Filters), env.Test.Filters...),
		Skips:   append(slices.Clone(lane.Selection.Skips), env.Test.Skips...),
	}
}

// resolve returns the lane's test products, in order, and the closure of
// targets they reach on its role.
func (lane Lane) resolve(ctx context.Context, env *task.Env) ([]string, swiftpkg.Closure, error) {
	manifest, err := env.Fetch(ctx, lane.Manifest, "manifest")
	if err != nil {
		return nil, swiftpkg.Closure{}, err
	}
	data, err := os.ReadFile(manifest)
	if err != nil {
		return nil, swiftpkg.Closure{}, err
	}
	products := slices.Clone(lane.Products)
	if len(products) == 0 {
		if products, err = swiftpkg.TestTargets(bytes.NewReader(data)); err != nil {
			return nil, swiftpkg.Closure{}, err
		}
		products = slices.DeleteFunc(products, func(name string) bool { return slices.Contains(lane.Exclude, name) })
	}
	closure, err := swiftpkg.TargetClosure(bytes.NewReader(data), platform(lane.Role), products)
	return products, closure, err
}

// sources are the root manifest, its pins, the local packages, and the
// directories of every target the lane's products reach on its role.
func (lane Lane) sources(ctx context.Context, env *task.Env, closure swiftpkg.Closure) ([]identity.Source, error) {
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

// renderNode is the DRM node the tests allocate on: the one
// NUCLEUS_TEST_DRM_RENDER_NODE names, otherwise the first render node this
// process can read and write, otherwise the first such primary node. vkms,
// which hosted runners load, exposes only a primary node.
func renderNode() (string, error) {
	render, _ := filepath.Glob("/dev/dri/renderD*")
	primary, _ := filepath.Glob("/dev/dri/card*")
	slices.Sort(render)
	slices.Sort(primary)
	candidates := append(render, primary...)
	if explicit := os.Getenv("NUCLEUS_TEST_DRM_RENDER_NODE"); explicit != "" {
		candidates = []string{explicit}
	}
	for _, candidate := range candidates {
		info, err := os.Stat(candidate)
		if err != nil || info.Mode()&os.ModeCharDevice == 0 {
			continue
		}
		if file, err := os.OpenFile(candidate, os.O_RDWR, 0); err == nil {
			file.Close()
			return candidate, nil
		}
	}
	return "", fmt.Errorf("the lane needs a readable and writable DRM node under /dev/dri; load vkms and grant its node, or set NUCLEUS_TEST_DRM_RENDER_NODE")
}

// withProducts adds to a failed lane's error what SwiftPM's build left in its
// products directories, which shows a test runner the build did not write.
func withProducts(err error, scratch string) error {
	directories, _ := filepath.Glob(filepath.Join(scratch, "out", "Products", "*"))
	for _, directory := range directories {
		entries, readErr := os.ReadDir(directory)
		if readErr != nil {
			continue
		}
		names := make([]string, 0, len(entries))
		for _, entry := range entries {
			names = append(names, entry.Name())
		}
		err = fmt.Errorf("%w\n%s holds: %v", err, directory, names)
	}
	return err
}
