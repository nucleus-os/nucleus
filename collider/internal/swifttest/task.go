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
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/swiftbuild"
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
	// Sanitizer builds the lane with this SwiftPM sanitizer, "address",
	// "undefined", or "thread", and runs it under options that stop at the
	// first report.
	Sanitizer string
	// Executables are harness products the lane builds and runs in place of
	// tests; each must exit zero.
	Executables []string
	// Measure builds the executables in release and runs each as a
	// benchmark, writing its measurements under the lane's "results" tree.
	Measure bool
	// Release builds the lane optimized, as shipped code runs.
	Release bool
	// Hardware names what the lane needs that no hosted runner has.
	Hardware string
}

// sanitizerOptions are each sanitizer's runtime options.
var sanitizerOptions = map[string][]string{
	"address": {
		"ASAN_OPTIONS=detect_leaks=1:halt_on_error=1:abort_on_error=1:strict_string_checks=1",
	},
	"undefined": {"UBSAN_OPTIONS=halt_on_error=1:abort_on_error=1:print_stacktrace=1"},
	"thread":    {"TSAN_OPTIONS=halt_on_error=1:abort_on_error=1:history_size=7:second_deadlock_stack=1"},
}

// lsanSuppressions lists the leaks the address lanes accept, each with its
// reason.
const lsanSuppressions = "tools/lsan-suppressions.txt"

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
		Name:     lane.Name,
		Role:     lane.Role,
		Group:    lane.group(),
		Hardware: lane.Hardware,
		Needs:    lane.needs(),
		Recipe:   recipe,
		Outputs:  lane.outputs(),
		Tools:    tools,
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
			arguments := append(products, string(selection))
			if lane.Sanitizer != "" {
				arguments = append(arguments, "sanitize="+lane.Sanitizer)
			}
			if len(lane.Executables) > 0 {
				arguments = append(arguments, "run=executables")
			}
			if lane.Measure {
				arguments = append(arguments, "measure")
			}
			if lane.Release {
				arguments = append(arguments, "configuration=release")
			}
			return identity.Inputs{
				Arguments: arguments,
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
			swift, variables, err := swiftbuild.Toolchain(lane.Role, env.Workspace)
			if err != nil {
				return nil, err
			}
			testVariables := variables
			if lane.Role == role.Linux && lane.Sanitizer == "" {
				// A crashing test prints the crashed thread's backtrace into its
				// log; sanitized lanes keep their sanitizer's own report. The
				// backtracer is named, not looked up, so a toolchain without it
				// fails here instead of crashing silently.
				backtracer := filepath.Join(filepath.Dir(filepath.Dir(swift)), "libexec", "swift", "linux", "swift-backtrace-static")
				if _, err := os.Stat(backtracer); err != nil {
					return nil, fmt.Errorf("%s: the toolchain has no backtracer: %w", lane.Name, err)
				}
				testVariables = append(slices.Clone(testVariables), "SWIFT_BACKTRACE=enable=yes,interactive=no,color=no,threads=crashed,swift-backtrace="+backtracer)
			}
			if lane.Sanitizer != "" {
				options, ok := sanitizerOptions[lane.Sanitizer]
				if !ok {
					return nil, fmt.Errorf("%s: no sanitizer %q", lane.Name, lane.Sanitizer)
				}
				testVariables = append(slices.Clone(testVariables), options...)
				testVariables = append(testVariables, "NUCLEUS_TEST_SEED=0x4e55434c455553")
				if lane.Sanitizer == "address" {
					testVariables = append(testVariables, "LSAN_OPTIONS=exitcode=23:report_objects=1:use_unaligned=0:suppressions="+filepath.Join(env.Workspace, lsanSuppressions))
				}
			}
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
			if lane.Sanitizer != "" {
				// A sanitized build is a different build: its own scratch
				// keeps it from evicting the plain lanes'.
				scratch += "-" + lane.Sanitizer
				common = []string{"--package-path", env.Workspace, "--scratch-path", scratch, "--sanitize=" + lane.Sanitizer}
			}
			results := filepath.Join(directory, "results")
			if lane.Measure || lane.Release {
				// Measurements and release gates are of optimized code. The
				// release gate also compiles for testing, so it builds in a
				// tree of its own rather than invalidating the benchmarks'.
				scratch += "-release"
				if lane.Release {
					scratch += "-testing"
				}
				common = []string{"--package-path", env.Workspace, "--scratch-path", scratch, "--configuration", "release"}
			}
			if lane.Measure {
				version := exec.CommandContext(ctx, swift, "--version")
				version.Env = variables
				reported, err := version.Output()
				if err != nil {
					return nil, fmt.Errorf("%s: read the Swift version: %w", lane.Name, err)
				}
				first, _, _ := strings.Cut(string(reported), "\n")
				testVariables = append(slices.Clone(testVariables), "NUCLEUS_BENCHMARK_SWIFT_VERSION="+strings.TrimSpace(first))
			}
			native := append(swiftbuild.NativeFlags(lane.Role, swift, skia), swiftbuild.SanitizerFlags(lane.Sanitizer)...)
			if lane.Release {
				// The release gate's suites import their modules @testable,
				// which an optimized build allows only when compiled for testing.
				native = append(native, "-Xswiftc", "-enable-testing")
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
			if len(lane.Executables) > 0 {
				show := exec.CommandContext(ctx, swift, append(append([]string{"build"}, common...), "--show-bin-path")...)
				show.Dir, show.Env = env.Workspace, variables
				bin, err := show.Output()
				if err != nil {
					return nil, fmt.Errorf("%s: locate the build products: %w", lane.Name, err)
				}
				for _, product := range products {
					step := lane.Name + "." + product
					build := append([]string{"build"}, common...)
					build = append(build, "--disable-automatic-resolution", "--product", product)
					build = append(build, native...)
					actions = append(actions,
						task.Action{
							Name: step + ".build", After: []string{previous}, Exclusive: true,
							Command: process.Command{Path: swift, Args: build, Dir: env.Workspace, Env: variables, Isolated: lane.Role == role.Linux},
						},
						task.Action{
							Name: step, After: []string{step + ".build"}, Exclusive: true,
							Command: process.Command{
								Path: filepath.Join(strings.TrimSpace(string(bin)), product), Dir: env.Workspace,
								Args: lane.runArguments(results, product),
								Env:  testVariables, Isolated: lane.Role == role.Linux,
							},
						})
					previous = step
				}
			}
			tests := products
			if len(lane.Executables) > 0 {
				tests = nil
			}
			for _, product := range tests {
				args := append([]string{"test"}, common...)
				args = append(args, "--disable-automatic-resolution", "--test-product", product)
				if lane.Role == role.Linux {
					// The runner step below built everything the tests run;
					// planning the package again would only repeat it.
					args = append(args, "--skip-build")
				}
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
			if err := os.WriteFile(output, data, 0644); err != nil {
				return nil, err
			}
			outputs := map[string]string{"record": output}
			if lane.Measure {
				outputs["results"] = filepath.Join(directory, "results.tar")
				if err := archive.Write(results, outputs["results"]); err != nil {
					return nil, err
				}
			}
			return outputs, nil
		},
	}
}

// group is the lane's build configuration: each builds its own tree.
func (lane Lane) group() string {
	switch {
	case lane.Sanitizer != "":
		return "sanitize-" + lane.Sanitizer
	case lane.Release:
		return "release-gate"
	case lane.Measure:
		return "benchmark"
	default:
		return "tests"
	}
}

func (lane Lane) outputs() []string {
	if lane.Measure {
		return []string{"record", "results"}
	}
	return []string{"record"}
}

// runArguments are an executable's arguments: a benchmark writes into its
// own directory of the results tree.
func (lane Lane) runArguments(results, product string) []string {
	if !lane.Measure {
		return nil
	}
	return []string{"--output", filepath.Join(results, product), "--iterations", "3"}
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
	if len(lane.Executables) > 0 {
		products = slices.Clone(lane.Executables)
	} else if len(products) == 0 {
		if products, err = swiftpkg.TestTargets(bytes.NewReader(data)); err != nil {
			return nil, swiftpkg.Closure{}, err
		}
		products = slices.DeleteFunc(products, func(name string) bool { return slices.Contains(lane.Exclude, name) })
	}
	closure, err := swiftpkg.TargetClosure(bytes.NewReader(data), swiftbuild.Platform(lane.Role), products)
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
	if lane.Sanitizer == "address" {
		paths = append(paths, lsanSuppressions)
	}
	return identity.GitSources(ctx, env.Workspace, paths)
}

// renderNode is the DRM render node the tests allocate on: the one
// NUCLEUS_TEST_DRM_RENDER_NODE names, otherwise the first this process can
// read and write. Its Vulkan device must be the node's GPU, which a software
// driver over a display-only node such as vkms's is not.
func renderNode() (string, error) {
	candidates, _ := filepath.Glob("/dev/dri/renderD*")
	slices.Sort(candidates)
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
	return "", fmt.Errorf("the lane needs a readable and writable DRM render node of a GPU under /dev/dri, or NUCLEUS_TEST_DRM_RENDER_NODE naming one")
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
