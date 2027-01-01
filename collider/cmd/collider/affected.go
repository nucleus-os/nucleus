package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"slices"
	"strings"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/affected"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/release"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/skia"
)

// mainline is what a checkout's work is compared with by default.
const mainline = "origin/main"

// affectedCommand shows which lanes a change reaches, and how closely.
func affectedCommand() *cobra.Command {
	var since string
	var asJSON, debug bool
	command := &cobra.Command{
		Use:   "affected",
		Short: "Show which test lanes the checkout's changes reach, and how closely",
		Long: "Compare the checkout, uncommitted files included, with where its work left " +
			"origin/main, and sort the test lanes the change reaches. A direct lane covers a " +
			"module whose files changed. A contract lane covers one whose own code compiled " +
			"differently against a changed interface. A downstream lane only links the " +
			"change. A benchmark that uses a changed module is named and never run. A suite " +
			"covers the modules it imports from its own area; a module without one is covered by what imports it. The command builds the changed " +
			"modules, and those that import a changed interface, to compare them with what " +
			"they were, and runs no test: collider test --changed runs the direct and " +
			"contract lanes, and the SDK's interface check when the change reaches it.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			options := plan.Options{Workspace: os.Getenv("BITMEADOW_WORKSPACE_ROOT"), Log: cmd.ErrOrStderr()}
			var err error
			if options.Repository, err = productRepository(productStore); err != nil {
				return err
			}
			if options.Verifier, err = product.NewVerifier(""); err != nil {
				return err
			}
			report, err := findAffected(cmd.Context(), options, configuration(debug), since)
			if err != nil {
				return err
			}
			if asJSON {
				encoder := json.NewEncoder(cmd.OutOrStdout())
				encoder.SetIndent("", "  ")
				return encoder.Encode(report)
			}
			writeAffected(cmd.OutOrStdout(), report, false)
			return nil
		},
	}
	command.Flags().StringVar(&since, "since", mainline, "Compare with the merge base of HEAD and this revision")
	command.Flags().BoolVar(&asJSON, "json", false, "Print the report as JSON")
	command.Flags().BoolVar(&debug, "debug", false, "Show the selection for test --changed --debug")
	return command
}

// findAffected builds the changed modules, compares their interfaces with
// the base's, and sorts the lanes the change reaches.
func findAffected(ctx context.Context, options plan.Options, test framework.Configuration, since string) (affected.Report, error) {
	base, edits, err := affected.Edits(ctx, options.Workspace, since)
	report := affected.Report{Base: base}
	if err != nil || len(edits) == 0 {
		return report, err
	}
	host, err := role.Host()
	if err != nil {
		return report, err
	}
	graph := catalog.Graph()
	tasks := catalog.From(graph, test)
	lanes := catalog.Lanes(graph, test, skia.Prebuilt(skia.Linux).Name, skia.Prebuilt(skia.MacOS).Name)
	keys, err := plan.Keys(ctx, options.Workspace, tasks, plan.EveryOutputFollowsItsKey)
	if err != nil {
		return report, err
	}
	order := make([]string, 0, len(tasks))
	for _, t := range tasks {
		order = append(order, t.Name)
	}
	reached, unread, err := affected.Reached(graph, order, keys, edits)
	if err != nil {
		return report, err
	}
	report.Unread = unread
	if check := release.CheckTask(host); reached[check] {
		report.Checks = append(report.Checks, check)
	}

	baseline, err := role.Load(options.Workspace)
	if err != nil {
		return report, err
	}
	build := framework.Build{Graph: graph, Configuration: test, Role: host}
	for _, lane := range lanes {
		// The lanes' build also names the Skia its compiles read.
		if lane.Build.Role == host && lane.Build.Configuration.Name == test.Name {
			build = lane.Build
			break
		}
	}
	modules := affected.Modules(graph, edits)
	contents := affected.Contents(ctx, options.Workspace, edits)
	compiles, earlier := map[string]string{}, map[string]affected.Compile{}
	for _, module := range graph.Modules {
		name := build.CompileTask(module.Name)
		if module.Kind == framework.TestSuite || module.Kind == framework.Executable {
			name = build.CompileTask(module.Name + ".objects")
		}
		// A module only another role builds has no task on this one.
		if slices.Contains(order, name) {
			compiles[module.Name] = name
			if module.Package == "" {
				earlier[name] = affected.Compile{Directory: module.Path, Arguments: func(sources []identity.Source) ([]string, error) {
					return build.CompileArguments(baseline, module, sources, contents)
				}}
			}
		}
	}
	resolve := func(names []string) (map[string]affected.Effect, error) {
		var patterns []string
		for _, name := range names {
			if compile := compiles[name]; compile != "" {
				patterns = append(patterns, compile)
			}
		}
		effects := map[string]affected.Effect{}
		if len(patterns) == 0 {
			return effects, nil
		}
		session, err := plan.Run(ctx, options, tasks, patterns)
		if session != nil {
			defer session.Close()
		}
		if err != nil {
			return nil, err
		}
		results := session.Results()
		before, err := affected.Before(ctx, results, edits, earlier, session.Produced)
		if err != nil {
			return nil, err
		}
		byTask := map[string]affected.Effect{}
		for _, result := range results {
			byTask[result.Task] = affected.Compare(result, before)
		}
		for _, name := range names {
			if effect, ok := byTask[compiles[name]]; ok {
				effects[name] = effect
			}
		}
		return effects, nil
	}
	reach, err := affected.Follow(graph, lanes, build, modules, resolve)
	if err != nil {
		return report, err
	}
	report.Unrecorded = reach.Unrecorded
	report.Modules, report.Lanes = affected.Lanes(graph, lanes, host, modules, reach, reached)
	if test.Name == framework.Debug.Name && len(options.Test.Filters) == 0 && len(options.Test.Skips) == 0 && os.Getenv("GITHUB_ACTIONS") != "true" {
		focusIteration(&report, host)
		options.LaneSkips = laneSkips(report)
	}
	return report, markPassed(ctx, options, test, host, &report)
}

// A missing comparison widens the selection. Editing a suite must exercise
// the edited cases, even when the suite also owns a stress matrix.
func focusIteration(report *affected.Report, host string) {
	if len(report.Unrecorded) != 0 {
		return
	}
	for _, module := range report.Modules {
		if module.Interface == affected.Unknown {
			return
		}
	}
	for i, lane := range report.Lanes {
		if lane.Role != host || lane.Needs != "" || lane.Group == affected.Downstream {
			continue
		}
		if !slices.ContainsFunc(report.Modules, func(module affected.Module) bool {
			return lane.Name == "test."+module.Name+"."+host
		}) {
			report.Lanes[i].Stress = catalog.StressTests(lane.Name)
		}
	}
}

func laneSkips(report affected.Report) map[string][]string {
	skips := map[string][]string{}
	for _, lane := range report.Lanes {
		if len(lane.Stress) > 0 {
			skips[lane.Name] = lane.Stress
		}
	}
	return skips
}

// markPassed finds the host's lanes that a passing record already judges.
func markPassed(ctx context.Context, options plan.Options, test framework.Configuration, host string, report *affected.Report) error {
	var names []string
	for _, lane := range report.Lanes {
		if lane.Role == host {
			names = append(names, lane.Name)
		}
	}
	if len(names) == 0 {
		return nil
	}
	options.DryRun, options.Log = true, io.Discard
	session, err := plan.Run(ctx, options, catalog.Tasks(test), names)
	if session != nil {
		defer session.Close()
	}
	if err != nil {
		return err
	}
	passed := map[string]bool{}
	for _, result := range session.Results() {
		passed[result.Task] = result.State == plan.StateHit || result.State == plan.StateCached
	}
	for i, lane := range report.Lanes {
		report.Lanes[i].Passed = lane.Role == host && passed[lane.Name]
	}
	return nil
}

// chosen are the lanes a run of the change selects: what judges it, on this
// host, and what it only relinks when downstream asks. The SDK's checks judge
// it too.
func chosen(report affected.Report, host string, downstream bool) []string {
	var names []string
	for _, lane := range report.Lanes {
		if lane.Role == host && lane.Needs == "" && (downstream || lane.Group != affected.Downstream) {
			names = append(names, lane.Name)
		}
	}
	return append(names, report.Checks...)
}

// writeAffected prints the change, the lanes a run of it selects, and every
// lane it leaves out, so nothing unrun goes unsaid.
func writeAffected(output io.Writer, report affected.Report, downstream bool) {
	host, _ := role.Host()
	fmt.Fprintf(output, "Changes since %.12s\n", report.Base)
	for _, module := range report.Modules {
		line := "  " + module.Name
		switch module.Interface {
		case affected.Unchanged:
			line += "  interface unchanged"
		case affected.Changed:
			line += "  interface changed"
		case affected.Unknown:
			line += "  interface counted as changed: nothing records what it was"
		}
		if !module.Covered {
			line += "  (no lane on this host covers it)"
		}
		fmt.Fprintln(output, line)
	}
	if len(report.Modules) == 0 {
		fmt.Fprintln(output, "  no module's files")
	}
	if len(report.Unrecorded) > 0 {
		fmt.Fprintf(output, "  %s counted as changed, since nothing records the build at the base: %s\n", count(len(report.Unrecorded), "importer"), some(report.Unrecorded))
	}
	// Hygiene checks documents, and Collider's Go tests its own code, so only
	// another file no task reads is news.
	collider := func(name string) bool { return strings.HasPrefix(name, "collider/") }
	unread := slices.DeleteFunc(slices.Clone(report.Unread), func(name string) bool {
		return collider(name) || strings.HasSuffix(name, ".md")
	})
	if len(unread) > 0 {
		fmt.Fprintf(output, "  %s no task reads: %s\n", count(len(unread), "file"), some(unread))
	}
	if slices.ContainsFunc(report.Unread, collider) {
		fmt.Fprintln(output, "  Collider's own code: run collider --go-tool test ./... from collider/")
	}
	selected := chosen(report, host, downstream)
	var named, skipped, passed, elsewhere, measures []string
	fmt.Fprintf(output, "Selected  %d\n", len(selected))
	for _, lane := range report.Lanes {
		switch {
		case lane.Role != host:
			if lane.Group == affected.Direct && lane.Needs == "" {
				elsewhere = append(elsewhere, lane.Name)
			}
		case lane.Group == affected.Measures:
			line := fmt.Sprintf("  %s  %s", lane.Name, strings.Join(lane.Modules, ", "))
			if lane.Passed {
				line += "  already measured"
			}
			measures = append(measures, line)
		case slices.Contains(selected, lane.Name):
			line := fmt.Sprintf("  %-10s %s  %s", lane.Group, lane.Name, strings.Join(lane.Modules, ", "))
			if lane.Passed {
				line += "  already passed"
			}
			fmt.Fprintln(output, strings.TrimRight(line, " "))
			if len(lane.Stress) > 0 {
				fmt.Fprintf(output, "    Stress tests left out: %s (full lane: collider test %s --debug)\n",
					strings.Join(lane.Stress, ", "), strings.TrimPrefix(lane.Name, "test."))
			}
		case lane.Passed:
			passed = append(passed, lane.Name)
		case lane.Needs != "":
			named = append(named, fmt.Sprintf("  %-10s %s  needs %s", lane.Group, lane.Name, lane.Needs))
		default:
			skipped = append(skipped, lane.Name)
		}
	}
	for _, check := range report.Checks {
		fmt.Fprintf(output, "  %-10s %s\n", "sdk", check)
	}
	if len(skipped) > 0 {
		fmt.Fprintf(output, "Not run: %s only link the change (--downstream runs them)\n  %s\n", count(len(skipped), "downstream lane"), strings.Join(skipped, "\n  "))
	}
	if len(named) > 0 {
		fmt.Fprintf(output, "Not run: %s only by name\n%s\n", count(len(named), "lane"), strings.Join(named, "\n"))
	}
	if len(measures) > 0 {
		fmt.Fprintf(output, "Measures this change, by name on a quiet machine\n%s\n", strings.Join(measures, "\n"))
	}
	if len(passed) > 0 {
		fmt.Fprintf(output, "Already passed as they stand: %s\n", some(passed))
	}
	if len(elsewhere) > 0 {
		fmt.Fprintf(output, "For the other host: %s\n", some(elsewhere))
	}
}

func count(n int, noun string) string {
	if n == 1 {
		return "1 " + noun
	}
	return fmt.Sprintf("%d %ss", n, noun)
}

// some lists names, and how many more when there are many.
func some(names []string) string {
	const shown = 8
	if len(names) <= shown {
		return strings.Join(names, ", ")
	}
	return fmt.Sprintf("%s and %d more", strings.Join(names[:shown], ", "), len(names)-shown)
}
