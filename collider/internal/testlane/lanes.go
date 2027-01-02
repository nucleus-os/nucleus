// Package testlane runs built programs and test suites.
package testlane

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/packageinput"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sessionprefix"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/systrace"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Lane runs test suites' runners, or executables, built in one
// configuration on one role.
type Lane struct {
	Name  string
	Build framework.Build
	// Suites are the test suites it runs; Executables the programs it runs
	// instead, such as benchmarks and sanitizer harnesses.
	Suites      []string
	Executables []string
	Selection   task.TestSelection
	// Measure runs benchmarks into a "results" tree.
	Measure bool
	// Libraries is a producer whose lib/ the runs load ahead of the
	// system's.
	Libraries string
	// Fixture is a producer whose tree the runs read, at the path in
	// BITMEADOW_TEST_FIXTURE.
	Fixture string
	// RenderNode passes the runs a GPU's DRM render node.
	RenderNode bool
	// VirtualDisplay builds a vkms display device with this many connectors
	// on the test seat for the runs and removes it after them, and opens that
	// seat to them; 0 builds none. The count names the device.
	VirtualDisplay int
	// Runtime is a development runtime task whose prefix the runs read from
	// BITMEADOW_TEST_SESSION_RUNTIME; it also opens the test seats to them,
	// where they build their own virtual displays and share out the tests. Their sessions hear
	// udev's device events, as a session on a seat does, so they stay off
	// the network through a socket filter rather than a network namespace.
	Runtime string
	// Shell supplies the native shell for a session lane.
	Shell string
	// OwnSeat runs the Runtime's sessions on this machine's own GPU,
	// connectors, and seat0, each from a VT with a logind session through
	// tools/session-testing's bitmeadow-test-session@ unit, instead of on the
	// test seat. The lane takes over the user's display while it runs, so it
	// runs only when named and confirmed, and it brings the session that was
	// in front back afterwards.
	OwnSeat bool
	// OwnDisplay runs a macOS lane's suites over the display of whoever is
	// logged in at this Mac, which the applications they launch fill. Like an
	// OwnSeat lane it runs only when named and confirmed.
	OwnDisplay bool
	Hardware   string
	// Metal runs a macOS lane's suites against the host's GPU, whose
	// drivers and compiler services no profile holds, so the lane runs on
	// the host.
	Metal bool
	// MetalValidation runs a macOS lane's suites under Metal's API and
	// shader validation, where the first fault ends the run.
	MetalValidation bool
	// Tools are the host's own packages the runs load, for a lane that
	// runs on the host. An isolated lane names none: its root holds the
	// test tree.
	Tools []string
}

// sanitizerOptions are each sanitizer's runtime options.
var sanitizerOptions = map[string][]string{
	"address":   {"ASAN_OPTIONS=detect_leaks=1:halt_on_error=1:abort_on_error=1:strict_string_checks=1"},
	"undefined": {"UBSAN_OPTIONS=halt_on_error=1:abort_on_error=1:print_stacktrace=1"},
	"thread":    {"TSAN_OPTIONS=halt_on_error=1:abort_on_error=1:history_size=7:second_deadlock_stack=1"},
}

// metalValidation checks what Metal 4 leaves to its caller: that resources
// are resident and alive, and that shaders stay inside them. A discarded
// attachment is filled with a color first, so a draw that counts on what it
// held, or leaves a part of it, shows.
var metalValidation = []string{
	"MTL_DEBUG_LAYER=1",
	"MTL_DEBUG_LAYER_VALIDATE_LOAD_ACTIONS=1",
	"MTL_DEBUG_LAYER_VALIDATE_STORE_ACTIONS=1",
	"MTL_SHADER_VALIDATION=1",
	"MTL_SHADER_VALIDATION_REPORT_TO_STDERR=1",
	"MTL_SHADER_VALIDATION_ABORT_ON_FAULT=1",
}

// lsanSuppressions lists the leaks the address lanes accept, each with its
// reason.
const lsanSuppressions = "tools/lsan-suppressions.txt"

// Record is a lane's passing result.
type Record struct {
	Runs      []string           `json:"runs"`
	Selection task.TestSelection `json:"selection"`
}

// Roots are what the lane builds.
func (lane Lane) Roots() []string { return append(slices.Clone(lane.Suites), lane.Executables...) }

// swiftTestingNoTestsFound is the status a Swift Testing runner exits with
// when no test matches its filters.
const swiftTestingNoTestsFound = 69

// repetitionArguments asks a Swift Testing run, through the tool's own
// repetition flag, to run each test count times and stop at the first
// failure; none for a single run.
func repetitionArguments(flag string, count int) []string {
	if count <= 1 {
		return nil
	}
	return []string{flag, strconv.Itoa(count), "--repeat-until", "fail"}
}

// selection is the lane's own selection narrowed by the run's: a test runs
// when it matches one of the lane's filters and one of the run's, and no skip
// of either. Swift Testing runs a test matching any one of its filters, so
// each pair of filters becomes one expression that requires both.
func (lane Lane) selection(env *task.Env) task.TestSelection {
	filters := slices.Clone(lane.Selection.Filters)
	if len(env.Test.Filters) > 0 {
		if len(filters) == 0 {
			filters = slices.Clone(env.Test.Filters)
		} else {
			var both []string
			for _, own := range lane.Selection.Filters {
				for _, run := range env.Test.Filters {
					both = append(both, "(?=.*(?:"+own+"))(?=.*(?:"+run+"))")
				}
			}
			filters = both
		}
	}
	return task.TestSelection{
		Seed:        env.Test.Seed,
		Filters:     filters,
		Skips:       append(slices.Clone(lane.Selection.Skips), env.Test.Skips...),
		Repetitions: env.Test.Repetitions,
		Trace:       env.Test.Trace,
		Sources:     env.Test.Sources,
		RenderDoc:   env.Test.RenderDoc,
		Nsight:      env.Test.Nsight,
	}
}

// run is one program a lane runs.
type run struct {
	Root string `json:"root"`
	// Product is the program's file in its tree's bin/.
	Product string `json:"product"`
	// Suite runs it as a Swift Testing runner, which takes the selection.
	Suite bool `json:"suite,omitempty"`
	// StartsSessions lets the run start Bitmeadow sessions.
	StartsSessions bool `json:"startsSessions,omitempty"`
}

// execution is the canonical description of a lane's runs: everything they
// read of the declarations. The programs and the libraries they load are
// consumed outputs beside it, so a changed library reaches the runs whether
// or not it changed a program's bytes.
type execution struct {
	Configuration  string   `json:"configuration"`
	Role           string   `json:"role"`
	Lane           string   `json:"lane"`
	Runs           []run    `json:"runs"`
	Libraries      []string `json:"libraries,omitempty"`
	Sanitizer      string   `json:"sanitizer,omitempty"`
	Measure        bool     `json:"measure,omitempty"`
	RenderNode     bool     `json:"renderNode,omitempty"`
	VirtualDisplay int      `json:"virtualDisplay,omitempty"`
	OwnSeat        bool     `json:"ownSeat,omitempty"`
	OwnDisplay     bool     `json:"ownDisplay,omitempty"`
	// Validation is the environment of a MetalValidation lane.
	Validation []string `json:"validation,omitempty"`
}

func (lane Lane) execution() execution {
	build := lane.Build
	e := execution{
		Configuration: build.Configuration.Name, Role: build.Role, Lane: lane.Name, Libraries: build.RuntimeLibraries(lane.Roots()), Sanitizer: build.Configuration.Sanitizer,
		Measure: lane.Measure, RenderNode: lane.RenderNode, VirtualDisplay: lane.VirtualDisplay, OwnSeat: lane.OwnSeat,
		OwnDisplay: lane.OwnDisplay,
	}
	if lane.MetalValidation {
		e.Validation = metalValidation
	}
	for _, root := range lane.Roots() {
		module := build.Graph.Module(root)
		product := module.Product
		if product == "" {
			product = module.Name
		}
		e.Runs = append(e.Runs, run{Root: root, Product: product, Suite: module.Kind == framework.TestSuite, StartsSessions: module.StartsSessions})
	}
	return e
}

// isolated reports whether the lane's runs need nothing of the host: no GPU
// node, display, seat, session or measurement. Such a lane runs in a root:
// on Linux one of the test environment's trees, which it keys on, and on
// macOS a profile that shows the role's Xcode, so its result holds on every
// host. Any other lane exercises the host it runs on.
func (lane Lane) isolated(described execution) bool {
	if lane.Runtime != "" || lane.RenderNode || lane.VirtualDisplay > 0 ||
		lane.Measure || lane.OwnSeat || lane.OwnDisplay || lane.Hardware != "" || lane.Metal {
		return false
	}
	return !slices.ContainsFunc(described.Runs, func(run run) bool { return run.StartsSessions })
}

// Task runs the lane's runners or executables. Its key reads their trees
// and the libraries they load, so it reruns exactly when something they
// link or load changed.
func (lane Lane) Task() task.Task {
	build := lane.Build
	described := lane.execution()
	libraries := described.Libraries
	isolated := lane.isolated(described)
	tools := append(build.RequiredTools(), lane.Tools...)
	var needs []string
	for _, root := range lane.Roots() {
		needs = append(needs, build.ProductTask(root))
	}
	for _, unit := range libraries {
		needs = append(needs, build.LinkTask(unit))
	}
	if lane.Libraries != "" {
		needs = append(needs, lane.Libraries)
	}
	if lane.Fixture != "" {
		needs = append(needs, lane.Fixture)
	}
	if lane.Runtime != "" {
		needs = append(needs, lane.Runtime, lane.Shell)
	}
	outputs := []string{"record"}
	if lane.Measure {
		outputs = append(outputs, "results")
	}
	// Lanes on the test seats share their virtual displays and input
	// devices, so they take turns.
	holds, interrupts := "", ""
	if lane.VirtualDisplay > 0 || lane.Runtime != "" {
		holds = "the test seats"
	}
	if lane.OwnSeat {
		holds, interrupts = ownSeat, "the display and input of this machine's own seat"
	}
	if lane.OwnDisplay {
		holds, interrupts = "this Mac's display", "the display of this Mac"
	}
	return task.Task{
		Name: lane.Name, Role: build.Role, Group: build.Configuration.Group, Hardware: lane.Hardware, Configuration: build.Configuration.Name,
		Measures: lane.Measure,
		// The machine's own display is where pacing and timing judge a
		// change, so nothing any checkout starts runs beside it.
		Alone: lane.OwnSeat || lane.OwnDisplay,
		Holds: holds, Interrupts: interrupts, Needs: needs, Recipe: identity.Module + "/internal/testlane", Outputs: outputs,
		Tools: tools,
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			var err error
			// A lane the host runs loads the Swift runtime of the
			// toolchain's tree beside the host's own libraries.
			switch {
			case build.Role == role.MacOS, build.Role == role.Windows:
				// A Mac's lane reads Xcode, and a Windows lane the role's
				// trees, which its key names.
			case isolated:
				err = build.TestRoot(lane.Roots()).Consume(env, consumed)
			case build.Role == role.Linux:
				err = linuxroot.Toolchain.Consume(env, consumed)
			}
			if err != nil {
				return identity.Inputs{}, err
			}
			for _, root := range lane.Roots() {
				if err := framework.Consume(env, consumed, "tree", build.ProductTask(root)); err != nil {
					return identity.Inputs{}, err
				}
			}
			for _, unit := range libraries {
				if err := framework.Consume(env, consumed, "tree", build.LinkTask(unit)); err != nil {
					return identity.Inputs{}, err
				}
			}
			if lane.Libraries != "" {
				if consumed["libraries"], err = env.Digest(lane.Libraries, "tree"); err != nil {
					return identity.Inputs{}, err
				}
			}
			if lane.Fixture != "" {
				if consumed["fixture"], err = env.Digest(lane.Fixture, "tree"); err != nil {
					return identity.Inputs{}, err
				}
			}
			if lane.Runtime != "" {
				if consumed["shell"], err = env.Digest(lane.Shell, "runtime"); err != nil {
					return identity.Inputs{}, err
				}
				if consumed["runtime"], err = env.Digest(lane.Runtime, "runtime"); err != nil {
					return identity.Inputs{}, err
				}
			}
			var sources []identity.Source
			if build.Configuration.Sanitizer == "address" {
				if sources, err = identity.GitSources(ctx, env.Workspace, []string{lsanSuppressions}); err != nil {
					return identity.Inputs{}, err
				}
			}
			selection, err := json.Marshal(lane.selection(env))
			if err != nil {
				return identity.Inputs{}, err
			}
			runs, err := json.Marshal(described)
			arguments := []string{string(runs), string(selection)}
			if label := os.Getenv("BITMEADOW_BENCHMARK_RUN"); lane.Measure && label != "" {
				arguments = append(arguments, "measurement="+label)
			}
			if lane.OwnSeat {
				// An attended run also runs the checks that ask the user to act.
				arguments = append(arguments, fmt.Sprintf("own-seat attended=%t", env.Attended), lane.waylandFixture())
			}
			return identity.Inputs{Arguments: arguments, Sources: sources, Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			var chain framework.RunEnvironment
			var err error
			if isolated {
				chain, err = build.TestEnvironment(ctx, env, lane.Roots(), directory)
			} else {
				chain, err = build.RunEnvironment(ctx, env)
			}
			if err != nil {
				return nil, err
			}
			variables, err := lane.variables(ctx, env, chain)
			if err != nil {
				return nil, err
			}
			if lane.VirtualDisplay > 0 || lane.Runtime != "" {
				if err := TestSeatReady(env.Workspace); err != nil {
					return nil, fmt.Errorf("%s: %w", lane.Name, err)
				}
			}
			if lane.Runtime != "" {
				archived, err := env.Fetch(ctx, lane.Runtime, "runtime")
				if err != nil {
					return nil, err
				}
				shell, err := env.Fetch(ctx, lane.Shell, "runtime")
				if err != nil {
					return nil, err
				}
				prefix := filepath.Join(directory, "runtime")
				if err := sessionprefix.Install(prefix, archived, shell); err != nil {
					return nil, err
				}
				variables = append(variables, "BITMEADOW_TEST_SESSION_RUNTIME="+prefix)
				if lane.OwnSeat {
					restore, err := holdOwnSeat(ctx)
					if err != nil {
						return nil, fmt.Errorf("%s: %w", lane.Name, err)
					}
					defer restore()
					variables = append(variables, "BITMEADOW_TEST_SESSION_TIER=seat")
					if display := lane.waylandFixture(); display != "" {
						variables = append(variables, display)
					}
					if env.Attended {
						variables = append(variables, "BITMEADOW_TEST_ATTENDED=1")
					}
				} else {
					variables = append(variables, "BITMEADOW_TEST_SESSION_TIER=kms", "LIBSEAT_BACKEND=noop")
				}
			}
			if lane.VirtualDisplay > 0 {
				card, remove, err := virtualDisplay(ctx, lane.VirtualDisplay)
				if err != nil {
					return nil, fmt.Errorf("%s: %w", lane.Name, err)
				}
				defer remove()
				// The test seat has no logind seat: its devices open through
				// libseat's noop backend, as a session on it opens them.
				variables = append(variables, "BITMEADOW_TEST_DRM_DISPLAY_NODE="+card,
					"BITMEADOW_TEST_SEAT="+testSeat(1), "LIBSEAT_BACKEND=noop")
			}
			// A product fetched rather than linked here finds its libraries
			// only once their trees are extracted where its run paths look.
			for _, unit := range libraries {
				if _, err := env.Tree(ctx, build.LinkTask(unit)); err != nil {
					return nil, err
				}
			}
			selection := lane.selection(env)
			if selection.Trace != "" {
				if err := systrace.Ready(env.Workspace, selection.Sources); err != nil {
					return nil, fmt.Errorf("%s: %w", lane.Name, err)
				}
				variables = append(variables, systrace.Variables(selection.Sources)...)
			}
			results := filepath.Join(directory, "results")
			var actions []task.Action
			var programs []string
			previous := []string{}
			for _, run := range described.Runs {
				root, product := run.Root, run.Product
				tree, err := env.Tree(ctx, build.ProductTask(root))
				if err != nil {
					return nil, err
				}
				var args []string
				var succeeds []int
				if run.Suite {
					for _, filter := range selection.Filters {
						args = append(args, "--filter", filter)
					}
					for _, skip := range selection.Skips {
						args = append(args, "--skip", skip)
					}
					args = append(args, repetitionArguments("--repetitions", selection.Repetitions)...)
					// A run's filter may select none of a runner's tests,
					// which Swift Testing reports by exiting 69.
					if len(env.Test.Filters) > 0 {
						succeeds = []int{swiftTestingNoTestsFound}
					}
				} else if lane.Measure {
					args = []string{"--output", filepath.Join(results, product), "--iterations", "3"}
				}
				// Runs share the machine's GPU and session services, so they
				// run one after another. Lanes run at once, so each test run
				// has its own /tmp: a test that starts an X server claims a
				// display there, and expects the name back when it ends. A
				// measurement runs as its references were taken.
				environment := variables
				if capture := selection.RenderDoc; capture != nil && root == "CompositorRendererLinuxTests" {
					layer, err := renderDocEnvironment(capture)
					if err != nil {
						return nil, err
					}
					environment = append(slices.Clone(variables), layer...)
					args = append(args, "--no-parallel")
					fmt.Fprintf(env.Log, "%s: capturing Vulkan work in %s\n", lane.Name, capture.Directory)
				}
				// A root has a /tmp of its own already.
				private := chain.Isolated && chain.Root == nil && lane.Runtime == "" && !lane.Measure
				if run.StartsSessions && private {
					// The host's user manager starts applications outside
					// the test's mount namespace. Share only the fixture
					// directory through the sandbox's TMPDIR bind mount.
					shared, err := os.MkdirTemp("/tmp", "ns-")
					if err != nil {
						return nil, err
					}
					defer os.RemoveAll(shared)
					environment = slices.DeleteFunc(slices.Clone(variables), func(value string) bool {
						return strings.HasPrefix(value, "TMPDIR=")
					})
					environment = append(environment, "TMPDIR="+shared)
				}
				if selection.Sources.CallStacks {
					// The test and every application it can launch.
					entries, err := os.ReadDir(filepath.Join(tree, "bin"))
					if err != nil {
						return nil, err
					}
					for _, entry := range entries {
						if !slices.Contains(programs, entry.Name()) {
							programs = append(programs, entry.Name())
						}
					}
				}
				program := filepath.Join(tree, "bin", product)
				if build.Platform() == framework.Windows {
					program += ".exe"
				}
				command := process.Command{
					Path: program, Args: args, Dir: env.Workspace,
					Env: environment, Isolated: chain.Isolated, Root: chain.Root, DeviceEvents: lane.Runtime != "",
					Delegated: run.StartsSessions, Succeeds: succeeds,
				}
				if private {
					command.Mounts = testMounts(command)
				}
				runs := []task.Action{{Name: lane.Name + "." + root, After: previous, Class: task.Test, Command: command}}
				if capture := selection.Nsight; capture != nil && root == "CompositorRendererLinuxTests" {
					action, err := nsightAction(runs[0], capture)
					if err != nil {
						return nil, err
					}
					fmt.Fprintf(env.Log, "%s: capturing %s in %s\n", lane.Name, capture.Frame, capture.Directory)
					runs = append(runs, action)
				}
				if lane.Runtime != "" && !lane.OwnSeat {
					claims := filepath.Join(directory, "claims", root)
					if err := os.MkdirAll(claims, 0755); err != nil {
						return nil, err
					}
					runs = acrossSeats(runs[0], claims)
				}
				previous = nil
				for _, run := range runs {
					previous = append(previous, run.Name)
				}
				actions = append(actions, runs...)
			}
			if lane.Measure {
				for _, root := range lane.Roots() {
					if err := os.MkdirAll(filepath.Join(results, root), 0755); err != nil {
						return nil, err
					}
				}
			}
			if selection.Trace != "" {
				recording, err := systrace.Start(ctx, filepath.Join(selection.Trace, lane.Name+".pftrace"), os.Getenv(testGPUVariable), selection.Sources, programs)
				if err != nil {
					return nil, fmt.Errorf("%s: %w", lane.Name, err)
				}
				fmt.Fprintf(env.Log, "%s: recording a system trace in %s\n", lane.Name, recording.Path)
				err = env.Execute(ctx, actions)
				if stopErr := recording.Stop(); err == nil && stopErr != nil {
					err = stopErr
				}
				if err != nil {
					return nil, err
				}
			} else if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			if capture := selection.RenderDoc; capture != nil {
				if err := checkCaptures(capture.Directory); err != nil {
					return nil, err
				}
			}
			if capture := selection.Nsight; capture != nil {
				if err := checkNsightCapture(capture); err != nil {
					return nil, err
				}
			}
			data, err := json.Marshal(Record{Runs: lane.Roots(), Selection: selection})
			if err != nil {
				return nil, err
			}
			outputs := map[string]string{"record": filepath.Join(directory, "record.json")}
			if err := os.WriteFile(outputs["record"], data, 0644); err != nil {
				return nil, err
			}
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

// Keep the checkout, executable and explicit temporary directory visible
// if they live under the test's private /tmp.
func testMounts(command process.Command) []process.Mount {
	mounts := []process.Mount{{Target: "/tmp"}}
	kept := []string{command.Dir, filepath.Dir(command.Path)}
	for _, variable := range command.Env {
		if directory, ok := strings.CutPrefix(variable, "TMPDIR="); ok {
			kept = append(kept, directory)
		}
	}
	slices.Sort(kept)
	for _, path := range slices.Compact(kept) {
		path = filepath.Clean(path)
		if strings.HasPrefix(path, "/tmp/") {
			mounts = append(mounts, process.Mount{Source: path, Target: path})
		}
	}
	return mounts
}

// The foreign compositor fixture alone opens this explicitly named socket.
// Never inherit the developer's display as the tests' default connection.
func (lane Lane) waylandFixture() string {
	const name = "BITMEADOW_TEST_WAYLAND_DISPLAY"
	if display := os.Getenv(name); lane.OwnSeat && filepath.IsAbs(display) {
		return name + "=" + display
	}
	return ""
}

// variables are the runs' environment.
func (lane Lane) variables(ctx context.Context, env *task.Env, chain framework.RunEnvironment) ([]string, error) {
	build := lane.Build
	variables := append(slices.Clone(chain.Variables), chain.RuntimeVariables...)
	sanitizer := build.Configuration.Sanitizer
	if build.Role == role.Linux && sanitizer == "" {
		// A crashing test prints the crashed thread's backtrace into its
		// log; sanitized lanes keep their sanitizer's own report. The
		// backtracer is named, not looked up, so a toolchain without it
		// fails here instead of crashing silently.
		const tool = "libexec/swift/linux/swift-backtrace-static"
		if _, err := os.Stat(filepath.Join(chain.Toolchain, "usr", tool)); err != nil {
			return nil, fmt.Errorf("%s: the toolchain has no backtracer: %w", lane.Name, err)
		}
		backtracer := filepath.Join(filepath.Dir(filepath.Dir(chain.Swiftc)), tool)
		variables = append(variables, "SWIFT_BACKTRACE=enable=yes,interactive=no,color=no,threads=crashed,swift-backtrace="+backtracer)
	}
	if seed := env.Test.Seed; seed != 0 {
		variables = append(variables, fmt.Sprintf("BITMEADOW_TEST_SEED=0x%x", seed))
	} else if sanitizer != "" {
		variables = append(variables, "BITMEADOW_TEST_SEED=0x4e55434c455553")
	}
	if sanitizer != "" {
		variables = append(variables, sanitizerOptions[sanitizer]...)
		if sanitizer == "address" {
			variables = append(variables, "LSAN_OPTIONS=exitcode=23:report_objects=1:use_unaligned=0:suppressions="+filepath.Join(env.Workspace, lsanSuppressions))
		}
	}
	if lane.MetalValidation {
		variables = append(variables, metalValidation...)
	}
	// A root holds no device of the host: its Vulkan loader finds the test
	// tree's software driver and nothing to be confined to.
	if build.Role == role.Linux && chain.Root == nil {
		chosen, found, err := testGPU("/sys/class/drm", os.Getenv(testGPUVariable))
		if err != nil {
			return nil, err
		}
		if found {
			variables = append(variables, chosen.deviceFilter())
		}
		if lane.RenderNode {
			if !found {
				return nil, fmt.Errorf("the lane needs a GPU's DRM render node under /dev/dri, or %s naming one", testGPUVariable)
			}
			if err := readWritable(chosen.renderNode); err != nil {
				return nil, err
			}
			variables = append(variables, testGPUVariable+"="+chosen.renderNode)
		}
	}
	if lane.Libraries != "" {
		libraries, err := env.Tree(ctx, lane.Libraries)
		if err != nil {
			return nil, err
		}
		variables = slices.DeleteFunc(variables, func(variable string) bool { return strings.HasPrefix(variable, "LD_LIBRARY_PATH=") })
		variables = append(variables, "LD_LIBRARY_PATH="+filepath.Join(libraries, "lib")+":"+chain.Runtime)
	}
	if lane.Fixture != "" {
		fixture, err := env.Tree(ctx, lane.Fixture)
		if err != nil {
			return nil, err
		}
		variables = append(variables, "BITMEADOW_TEST_FIXTURE="+fixture)
	}
	if lane.Measure {
		version := exec.CommandContext(ctx, chain.Swiftc, "--version")
		version.Env = chain.Variables
		reported, err := version.Output()
		if err != nil {
			return nil, fmt.Errorf("%s: read the Swift version: %w", lane.Name, err)
		}
		first, _, _ := strings.Cut(string(reported), "\n")
		variables = append(variables, "BITMEADOW_BENCHMARK_SWIFT_VERSION="+strings.TrimSpace(first))
	}
	return variables, nil
}

// testSeats is how many seats tools/session-testing assigns virtual displays
// and test input devices to.
const testSeats = 4

// testSeat names a test seat, counted from 1.
func testSeat(number int) string { return fmt.Sprintf("seat-bitmeadow-test-%d", number) }

// acrossSeats runs a session suite once on each test seat at the same time.
// Each run goes through the whole suite one test at a time and claims a test
// in claims before running it, so every test runs on whichever seat is free
// first, and on one alone.
func acrossSeats(run task.Action, claims string) []task.Action {
	var runs []task.Action
	for number := 1; number <= testSeats; number++ {
		seat := run
		seat.Name = fmt.Sprintf("%s.seat-%d", run.Name, number)
		seat.Command.Env = append(slices.Clone(run.Command.Env),
			"BITMEADOW_TEST_SEAT="+testSeat(number), "BITMEADOW_TEST_CLAIMS="+claims)
		runs = append(runs, seat)
	}
	return runs
}

// ownSeat is what an OwnSeat lane holds: the machine's own seat.
const ownSeat = "seat0"

// holdOwnSeat records seat0's active session before an OwnSeat lane runs.
// The returned function stops every test session unit still running and
// activates that session again, so a lane whose test died mid-session
// still hands the display back.
func holdOwnSeat(ctx context.Context) (func(), error) {
	output, err := exec.CommandContext(ctx, "loginctl", "show-seat", ownSeat, "--property=ActiveSession", "--value").Output()
	if err != nil {
		return nil, fmt.Errorf("read %s's active session: %w", ownSeat, err)
	}
	previous := strings.TrimSpace(string(output))
	return func() {
		ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 60*time.Second)
		defer cancel()
		_ = exec.CommandContext(ctx, "systemctl", "--no-ask-password", "stop", "bitmeadow-test-session@*.service").Run()
		if previous != "" {
			_ = exec.CommandContext(ctx, "loginctl", "activate", previous).Run()
		}
	}, nil
}

// testSeatStamp is where tools/session-testing/install records the
// sha256sum lines of the sources it installed.
const testSeatStamp = "/usr/local/share/bitmeadow/test-seat.sha256"

// TestSeatReady reports why this machine cannot run the lanes that use the
// test seat: vkms not loaded, /dev/uinput not writable, or an installation
// of tools/session-testing missing or older than the workspace's.
func TestSeatReady(workspace string) error {
	const install = "; collider setup --install installs it (tools/session-testing/install)"
	if _, err := os.Stat("/sys/kernel/config/vkms"); err != nil {
		return fmt.Errorf("vkms is not loaded with configfs%s", install)
	}
	installed, err := os.ReadFile(testSeatStamp)
	if err != nil {
		return fmt.Errorf("the test seat is not installed%s", install)
	}
	sources, err := systrace.Sums(filepath.Join(workspace, "tools", "session-testing"))
	if err != nil {
		return err
	}
	if string(installed) != sources {
		return fmt.Errorf("the test seat installed on this machine is older than tools/session-testing%s", install)
	}
	if file, err := os.OpenFile("/dev/uinput", os.O_WRONLY, 0); err != nil {
		return fmt.Errorf("/dev/uinput is not writable by this user%s", install)
	} else {
		file.Close()
	}
	return nil
}

// virtualDisplay builds the first test seat's vkms device through
// the bitmeadow-vkms@ unit tools/session-testing/install provides, and returns
// its primary node once udev has granted it, and a function that removes the
// device.
func virtualDisplay(ctx context.Context, connectors int) (string, func(), error) {
	unit := fmt.Sprintf("bitmeadow-vkms@1-%d.service", connectors)
	systemctl := func(ctx context.Context, verb string) error {
		output, err := exec.CommandContext(ctx, "systemctl", "--no-ask-password", verb, unit).CombinedOutput()
		if err != nil {
			return fmt.Errorf("systemctl %s %s: %w: %s", verb, unit, err, strings.TrimSpace(string(output)))
		}
		return nil
	}
	if err := systemctl(ctx, "start"); err != nil {
		return "", nil, fmt.Errorf("build the virtual display (install tools/session-testing first): %w", err)
	}
	remove := func() {
		ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 30*time.Second)
		defer cancel()
		_ = systemctl(ctx, "stop")
	}
	pattern := fmt.Sprintf("/sys/devices/faux/bitmeadow-test-1-%d/drm/card*", connectors)
	for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); time.Sleep(50 * time.Millisecond) {
		cards, _ := filepath.Glob(pattern)
		if len(cards) != 1 {
			continue
		}
		node := filepath.Join("/dev/dri", filepath.Base(cards[0]))
		if file, err := os.OpenFile(node, os.O_RDWR, 0); err == nil {
			file.Close()
			return node, remove, nil
		}
	}
	remove()
	return "", nil, fmt.Errorf("the virtual display's primary node never became readable and writable; is the test seat's udev rule installed?")
}

// readWritable fails unless this process can open the node to render.
func readWritable(node string) error {
	file, err := os.OpenFile(node, os.O_RDWR, 0)
	if err != nil {
		return fmt.Errorf("the tests' GPU: %w", err)
	}
	return file.Close()
}

// Tasks declares every lane's runs and the builds they need, each build
// once however many lanes share it.
func Tasks(graph framework.Graph, lanes []Lane) []task.Task {
	var tasks []task.Task
	for _, pkg := range graph.Packages {
		switch name := framework.PackageTask(pkg.Name); {
		case !pkg.Builds():
		case pkg.Local != "":
			tasks = append(tasks, packageinput.Pinned(name, pkg.Local, pkg.URL, pkg.Submodules...))
		default:
			tasks = append(tasks, packageinput.Source(name, pkg.URL, pkg.Revision, pkg.Submodules...))
		}
	}
	seen := map[string]bool{}
	type key struct{ configuration, role string }
	roots := map[key][]string{}
	builds := map[key]framework.Build{}
	var order []key
	for _, lane := range lanes {
		k := key{lane.Build.Configuration.Name, lane.Build.Role}
		if _, ok := builds[k]; !ok {
			order = append(order, k)
			builds[k] = lane.Build
		}
		roots[k] = append(roots[k], lane.Roots()...)
	}
	for _, k := range order {
		// An uninstrumented build also builds every root of its platform,
		// so each module an editor serves has a task, whether or not a
		// lane reaches it. A build without Skia, as the Windows role's is
		// until it builds Skia itself, builds only what its lanes reach.
		// So does one without test access, as the SDK's is: most suites
		// cannot compile against it.
		if build := builds[k]; build.Configuration.Sanitizer == "" && build.Skia != "" && !build.Configuration.DisableTesting {
			roots[k] = append(roots[k], build.Graph.Roots(build.Platform())...)
		}
		for _, built := range builds[k].Tasks(roots[k]) {
			if !seen[built.Name] {
				seen[built.Name] = true
				tasks = append(tasks, built)
			}
		}
	}
	for _, lane := range lanes {
		tasks = append(tasks, lane.Task())
	}
	return tasks
}
