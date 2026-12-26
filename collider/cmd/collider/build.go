package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"text/tabwriter"
	"time"

	"github.com/spf13/cobra"
	"golang.org/x/term"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/runstore"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/testlane"
)

// A mode is one of the commands that resolve tasks.
type mode int

const (
	modeBuild mode = iota
	modeTest
	modePlan
)

func buildCommand() *cobra.Command { return resolveCommand(modeBuild) }

// testCommand resolves test tasks like build, narrowed by a test selection
// that enters only those tasks' keys.
func testCommand() *cobra.Command { return resolveCommand(modeTest) }

// planCommand shows what build would do without executing anything.
func planCommand() *cobra.Command { return resolveCommand(modePlan) }

func resolveCommand(mode mode) *cobra.Command {
	var options plan.Options
	var repositoryName, trustedRoot, resultsPath, expectPath string
	var shareWithRun bool
	var outputs []string
	var asJSON, debug, interruptDesktop, trace, traceGPUState, traceStacks, changed, downstream bool
	var since, renderDoc, nsight string
	command := &cobra.Command{Args: cobra.MinimumNArgs(1)}
	switch mode {
	case modeBuild:
		command.Use, command.Short = "build PATTERN...", "Fetch, reuse, or build the tasks whose names match"
		command.Long = "Resolve each matching task and its dependencies in order. A task whose " +
			"product is verified on the registry is a hit, and one this account built " +
			"before is reused. This host executes any other miss of its own role, under " +
			"the declared key when it matches collider/roles.json and under a local key " +
			"of its own toolchains otherwise. Patterns use shell glob syntax over task names."
	case modeTest:
		command.Use, command.Short = "test {LANE... | --changed}", "Run the test lanes whose names match, reusing passing records"
		command.Long = "Run each test lane whose name, after test., matches a pattern, as " +
			"build resolves tasks: a lane whose passing record exists for its sources, " +
			"products, and selection runs no test. Filters and skips use the test tool's " +
			"syntax and enter only the lanes' keys. With --changed, run the lanes that " +
			"judge the checkout's changes instead, as collider affected sorts them, and " +
			"list the lanes left out."
		command.Args = func(cmd *cobra.Command, args []string) error {
			if changed {
				return cobra.NoArgs(cmd, args)
			}
			if downstream || cmd.Flags().Changed("since") {
				return errors.New("--since and --downstream go with --changed")
			}
			return cobra.MinimumNArgs(1)(cmd, args)
		}
	case modePlan:
		command.Use, command.Short = "plan PATTERN...", "Show what build would fetch, reuse, and execute, and why"
		command.Long = "Resolve like build without executing. Each task reports its key, " +
			"whether it is a hit, a reused local result, or would execute, and the " +
			"facts in which this host differs from its declared role. A task that " +
			"reads a pending task's outputs waits on it, since its key is not known yet."
	}
	command.RunE = func(cmd *cobra.Command, args []string) error {
		options.Workspace = os.Getenv("NUCLEUS_WORKSPACE_ROOT")
		options.Log = cmd.ErrOrStderr()
		options.DryRun = mode == modePlan
		requested := make(map[string]string, len(outputs))
		for _, output := range outputs {
			slot, path, ok := strings.Cut(output, "=")
			if !ok || !strings.Contains(slot, ":") || path == "" {
				return fmt.Errorf("expected --output TASK:SLOT=PATH, got %q", output)
			}
			requested[slot] = path
		}
		var err error
		if options.Prove && !options.Reproduce {
			return fmt.Errorf("--prove records reproductions: give it with --reproduce")
		}
		switch {
		case options.Publish:
			ctx, cancel := context.WithCancel(cmd.Context())
			defer cancel()
			options.Repository, err = publisherRepository(ctx, repositoryName)
		case options.Prove:
			options.Repository, err = witnessRepository(repositoryName)
		default:
			options.Repository, err = productRepository(repositoryName)
		}
		if err != nil {
			return err
		}
		if options.Verifier, err = product.NewVerifier(trustedRoot); err != nil {
			return err
		}
		if options.Publish || options.Prove {
			if options.Signer, err = product.NewSigner(options.Verifier, secrets.identity); err != nil {
				return err
			}
		}
		if shareWithRun {
			if options.Run, err = runstore.FromJob(secrets.runtime); err != nil {
				return err
			}
		}
		if options.Await > 0 && os.Getenv("GITHUB_RUN_ID") != "" {
			options.Attempt = os.Getenv("GITHUB_RUN_ID") + "-" + os.Getenv("GITHUB_RUN_ATTEMPT")
			if err := watchProducers(&options, os.Getenv("COLLIDER_PRODUCERS")); err != nil {
				return err
			}
		}
		options.Job = os.Getenv("COLLIDER_JOB")
		// A hosted runner names its image; a run's record keeps it beside
		// the machine's own description.
		if image := os.Getenv("ImageOS"); image != "" {
			options.Image = strings.TrimSuffix(image+" "+os.Getenv("ImageVersion"), " ")
		}
		options.Shared = strings.Fields(os.Getenv("COLLIDER_SHARED_TASKS"))
		if expectPath != "" {
			data, err := os.ReadFile(expectPath)
			if err != nil {
				return err
			}
			if err := json.Unmarshal(data, &options.Expect); err != nil {
				return fmt.Errorf("read %s: %w", expectPath, err)
			}
			options.DeclaredKeys = true
		}
		if options.Test.Repetitions < 0 {
			return fmt.Errorf("--repeat takes a count of at least one, not %d", options.Test.Repetitions)
		}
		if options.Test.Repetitions == 1 {
			// One run is the default: it shares the default's records.
			options.Test.Repetitions = 0
		}
		if trace {
			options.Test.Trace = filepath.Join(options.Workspace, ".nucleus", "traces", time.Now().UTC().Format("20060102T150405.000Z"))
			options.Test.TraceWithoutGPUState = !traceGPUState
			options.Test.TraceWithoutStacks = !traceStacks
		} else if cmd.Flags().Changed("trace-gpu-state") || cmd.Flags().Changed("trace-stacks") {
			return errors.New("--trace-gpu-state and --trace-stacks go with --trace")
		}
		patterns := args
		if mode == modeTest {
			// Test tasks live under test.: `collider test core.*`.
			patterns = make([]string, len(args))
			for i, pattern := range args {
				patterns[i] = "test." + pattern
			}
		}
		if cmd.Flags().Changed("renderdoc") {
			options.Test.RenderDoc, err = testlane.NewRenderDocCapture(options.Workspace, renderDoc, patterns, options.Test)
			if err != nil {
				return err
			}
		}
		if cmd.Flags().Changed("nsight") {
			options.Test.Nsight, err = testlane.NewNsightCapture(options.Workspace, nsight, patterns, options.Test)
			if err != nil {
				return err
			}
		}
		if changed {
			// The modules build as any build does; only the lanes take the
			// test selection.
			building := plan.Options{Workspace: options.Workspace, Repository: options.Repository, Verifier: options.Verifier, Log: options.Log}
			report, err := findAffected(cmd.Context(), building, configuration(debug), since)
			if err != nil {
				return err
			}
			writeAffected(cmd.OutOrStdout(), report, downstream)
			host, err := role.Host()
			if err != nil {
				return err
			}
			if patterns = chosen(report, host, downstream); len(patterns) == 0 {
				return nil
			}
		}
		options.Confirm = func(t task.Task) (bool, error) {
			return confirmInterruption(cmd, t, interruptDesktop)
		}
		local := patterns
		if options.Publish || shareWithRun || options.DeclaredKeys {
			local = nil
		}
		tasks := catalog.Local(configuration(debug), local)
		session, runErr := plan.Run(cmd.Context(), options, tasks, patterns)
		if session == nil {
			return runErr
		}
		defer session.Close()
		if runErr == nil {
			for slot, path := range requested {
				name, slot, _ := strings.Cut(slot, ":")
				local, err := session.Fetch(cmd.Context(), name, slot)
				if err != nil {
					return err
				}
				if err := copyFile(local, path); err != nil {
					return err
				}
			}
		}
		results := session.Results()
		if mode == modePlan {
			if err := report(cmd, results, asJSON); err != nil {
				return err
			}
		}
		if resultsPath != "" {
			data, err := json.MarshalIndent(results, "", "  ")
			if err != nil {
				return err
			}
			if err := os.WriteFile(resultsPath, append(data, '\n'), 0644); err != nil {
				return err
			}
		}
		return runErr
	}
	flags := command.Flags()
	flags.StringVar(&repositoryName, "repository", "ghcr.io/nucleus-os/products", "Product repository")
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.StringVar(&resultsPath, "results", "", "Write each task's result, with its key's canonical inputs, as JSON")
	flags.BoolVar(&debug, "debug", false, "Build the tests and the runtime without optimization, to step through them in a debugger; nothing published serves them")
	flags.StringVar(&expectPath, "expect-keys", "", "Require this host to derive the keys a JSON object maps task names to, as collider ci jobs wrote them")
	if mode == modePlan {
		flags.BoolVar(&asJSON, "json", false, "Print the results as JSON instead of a table")
	} else {
		flags.BoolVar(&options.FetchOnly, "fetch-only", false, "Fail instead of executing a miss")
		flags.BoolVar(&options.Reproduce, "reproduce", false, "Re-execute this host's selected tasks and require their outputs to match the stored products; with --await, a task whose product another job is still building executes at once and is compared when that job publishes it")
		flags.BoolVar(&options.Prove, "prove", false, "With --reproduce, record each reproduction that matched in the product store, signed with the job's identity and written with the registry credentials")
		flags.BoolVar(&options.Publish, "publish", false, "Publish executed results with the registry credentials")
		flags.StringArrayVar(&outputs, "output", nil, "Copy a resolved output to a path (TASK:SLOT=PATH)")
		flags.DurationVar(&options.WaitForCI, "wait-for-ci", 0, "When the protected CI run of this clean revision is still producing a missing product, wait up to this long for it instead of building it")
		flags.BoolVar(&shareWithRun, "share-with-run", false, "Exchange unpublished results and failures with the other jobs of this GitHub Actions run, through its artifacts")
		flags.DurationVar(&options.Await, "await", 0, "Execute only the named tasks of this role, and wait up to this long for every other task's product, published or shared with the run by the job that names it")
		flags.BoolVar(&interruptDesktop, "interrupt-desktop", false, "Run a task that takes over this machine's display without asking; a task that needs the user at the machine skips that part")
		command.MarkFlagsMutuallyExclusive("fetch-only", "reproduce", "publish", "share-with-run")
	}
	if mode == modeTest {
		flags.BoolVar(&changed, "changed", false, "Run the lanes that judge the checkout's changes: those that cover a changed module, or one that compiles against a changed interface, and the SDK's interface check when they reach it")
		flags.StringVar(&since, "since", mainline, "With --changed, compare with the merge base of HEAD and this revision")
		flags.BoolVar(&downstream, "downstream", false, "With --changed, also run the lanes that only link the change")
	}
	if mode != modeBuild {
		flags.Uint64Var(&options.Test.Seed, "seed", 0, "Set NUCLEUS_TEST_SEED for native test lanes and include it in their keys (zero keeps the suite default)")
		flags.StringArrayVar(&options.Test.Filters, "filter", nil, "Run only the tests matching this filter (repeatable)")
		flags.StringArrayVar(&options.Test.Skips, "skip", nil, "Skip the tests matching this filter (repeatable)")
		flags.IntVar(&options.Test.Repetitions, "repeat", 0, "Run each selected test this many times in one process, stopping at the first failure; a count enters the lanes' keys like a filter")
		flags.BoolVar(&trace, "trace", false, "Record a system trace of each lane with Perfetto, the kernel's events beside the session's trace markers, under .nucleus/traces; a traced lane always runs")
		flags.BoolVar(&traceGPUState, "trace-gpu-state", true, "With --trace, sample an NVIDIA GPU's clocks and state through nvidia-smi; =false shows whether the sampling disturbs the work")
		flags.BoolVar(&traceStacks, "trace-stacks", true, "With --trace, sample the call stacks of the lane's programs; =false when judging frame deadlines, since a sample can stop a thread for milliseconds")
		flags.StringVar(&renderDoc, "renderdoc", "", "Capture a filtered Vulkan fixture in gpu-headless.linux-x86_64 or gpu-drm.linux-x86_64 under .nucleus/renderdoc using this unpacked RenderDoc directory")
		flags.StringVar(&nsight, "nsight", "", "Capture one named Vulkan frame under .nucleus/nsight with ngfx-capture on PATH and one gpu-headless.linux-x86_64 --filter")
		command.MarkFlagsMutuallyExclusive("renderdoc", "nsight", "trace")
	}
	return command
}

// confirmInterruption asks at the terminal before t takes over what of the
// user's it interrupts. It answers whether the user is at the machine: a
// confirmation at the terminal says so, and --interrupt-desktop does not.
func confirmInterruption(cmd *cobra.Command, t task.Task, given bool) (bool, error) {
	if given {
		return false, nil
	}
	if !term.IsTerminal(int(os.Stdin.Fd())) {
		return false, fmt.Errorf("%s takes over %s; run it from a terminal to confirm, or pass --interrupt-desktop", t.Name, t.Interrupts)
	}
	fmt.Fprintf(cmd.ErrOrStderr(), "%s takes over %s while it runs. Continue? [y/N] ", t.Name, t.Interrupts)
	answer, err := bufio.NewReader(os.Stdin).ReadString('\n')
	if err != nil && answer == "" {
		return false, fmt.Errorf("%s: no confirmation: %w", t.Name, err)
	}
	switch strings.ToLower(strings.TrimSpace(answer)) {
	case "y", "yes":
		return true, nil
	}
	return false, fmt.Errorf("%s: not confirmed", t.Name)
}

// report prints a plan's results.
func report(cmd *cobra.Command, results []plan.Result, asJSON bool) error {
	if asJSON {
		encoder := json.NewEncoder(cmd.OutOrStdout())
		encoder.SetIndent("", "  ")
		return encoder.Encode(results)
	}
	table := tabwriter.NewWriter(cmd.OutOrStdout(), 0, 4, 2, ' ', 0)
	fmt.Fprintln(table, "TASK\tKEY\tSTATE\tWHY")
	for _, result := range results {
		key := result.Key
		if len(key) > 12 {
			key = key[:12]
		}
		var why []string
		if result.Miss != "" {
			why = append(why, result.Miss)
		}
		if result.Cause != "" {
			why = append(why, result.Cause)
		}
		why = append(why, result.Changed...)
		if len(result.Blocked) > 0 {
			why = append(why, "needs "+strings.Join(result.Blocked, ", "))
		}
		why = append(why, result.Differences...)
		fmt.Fprintf(table, "%s\t%s\t%s\t%s\n", result.Task, key, result.State, strings.Join(why, "; "))
	}
	return table.Flush()
}

func copyFile(from, to string) error {
	data, err := os.ReadFile(from)
	if err != nil {
		return err
	}
	return os.WriteFile(to, data, 0644)
}

// configuration is what the tests and the runtime build in: Release, which
// CI publishes, or Debug when a developer asks to debug.
func configuration(debug bool) framework.Configuration {
	if debug {
		return framework.Debug
	}
	return framework.Release
}
