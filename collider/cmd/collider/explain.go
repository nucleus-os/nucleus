package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"
	"unicode"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/actionstrace"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/execution"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/explain"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

// explainCommand says why keys changed between two resolutions.
func explainCommand() *cobra.Command {
	var from, to, trustedRoot string
	var asJSON bool
	command := &cobra.Command{
		Use:   "explain [PATTERN...]",
		Short: "Show which inputs changed a task's key, down to the first change on each path",
		Long: "Compare two resolutions of the tasks whose names match and show, for each " +
			"key that differs, the inputs that changed: sources, recipe files, " +
			"arguments, tools, and consumed producer outputs, each consumed output " +
			"followed by what changed in its producer. By default the earlier " +
			"resolution is what this checkout last accepted for each task and the " +
			"later one is a plan of the patterns now. --from and --to name recorded " +
			"resolutions instead: a run from collider runs, a run directory such as a " +
			"job's downloaded run records, or a --results file. Without patterns, " +
			"which needs both, summarize every task: how many keys changed, the first " +
			"changed inputs with the tasks each reaches, and the tasks whose key is " +
			"the same but which were retrieved differently.",
		RunE: func(cmd *cobra.Command, patterns []string) error {
			workspace := os.Getenv("BITMEADOW_WORKSPACE_ROOT")
			var before, after explain.Set
			var err error
			if from == "" {
				before, err = explain.Remembered(workspace)
			} else {
				before, err = explain.Load(recorded(workspace, from))
			}
			if err != nil {
				return err
			}
			if to != "" {
				if after, err = explain.Load(recorded(workspace, to)); err != nil {
					return err
				}
			} else {
				if len(patterns) == 0 {
					return errors.New("name the tasks to plan, or both --from and --to")
				}
				options := plan.Options{Workspace: workspace, Log: cmd.ErrOrStderr(), DryRun: true}
				if options.Repository, err = productRepository("ghcr.io/bitmeadowhq/products"); err != nil {
					return err
				}
				if options.Verifier, err = product.NewVerifier(trustedRoot); err != nil {
					return err
				}
				session, runErr := plan.Run(cmd.Context(), options, catalog.Local(framework.Release, patterns), patterns)
				if session == nil {
					return runErr
				}
				defer session.Close()
				if runErr != nil {
					return runErr
				}
				data, err := json.Marshal(session.Results())
				if err != nil {
					return err
				}
				var records []explain.Record
				if err := json.Unmarshal(data, &records); err != nil {
					return err
				}
				after = explain.NewSet(records)
			}
			if len(patterns) == 0 {
				return summarizeChanges(cmd, before, after, asJSON)
			}
			var names []string
			for _, name := range union(before, after) {
				for _, pattern := range patterns {
					matched, err := path.Match(pattern, name)
					if err != nil {
						return fmt.Errorf("task pattern %q: %w", pattern, err)
					}
					if matched {
						names = append(names, name)
						break
					}
				}
			}
			if len(names) == 0 {
				return fmt.Errorf("neither resolution has a task matching %s", strings.Join(patterns, ", "))
			}
			explanations := make([]explain.Explanation, 0, len(names))
			for _, name := range names {
				explanations = append(explanations, explain.Compare(name, before, after))
			}
			if asJSON {
				encoder := json.NewEncoder(cmd.OutOrStdout())
				encoder.SetIndent("", "  ")
				return encoder.Encode(explanations)
			}
			for _, explanation := range explanations {
				if err := explanation.Write(cmd.OutOrStdout()); err != nil {
					return err
				}
			}
			return nil
		},
	}
	flags := command.Flags()
	flags.StringVar(&from, "from", "", "The earlier resolution: a run ID, a run directory, or a --results file (default: what this checkout last accepted)")
	flags.StringVar(&to, "to", "", "The later resolution: a run ID, a run directory, or a --results file (default: a plan of the patterns now)")
	flags.BoolVar(&asJSON, "json", false, "Print the explanations as JSON")
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	return command
}

// recorded is the path of a recorded resolution: name itself when it is a
// path, or the checkout's run of that ID.
func recorded(workspace, name string) string {
	if _, err := os.Stat(name); err == nil {
		return name
	}
	return filepath.Join(workspace, ".bitmeadow", "runs", name)
}

func union(before, after explain.Set) []string {
	var names []string
	for name := range before {
		names = append(names, name)
	}
	for name := range after {
		if _, ok := before[name]; !ok {
			names = append(names, name)
		}
	}
	slices.Sort(names)
	return names
}

// changeSummary is every task of two resolutions compared.
type changeSummary struct {
	Unchanged int `json:"unchanged"`
	Changed   int `json:"changed"`
	Added     int `json:"added"`
	Removed   int `json:"removed"`
	// First are the first changed inputs, each with the tasks it reaches.
	First []firstChange `json:"first"`
	// Outcomes are the tasks whose key is the same and whose retrieval
	// differs.
	Outcomes []explain.Explanation `json:"outcomes,omitempty"`
}

type firstChange struct {
	Change string   `json:"change"`
	Tasks  []string `json:"tasks"`
}

func summarizeChanges(cmd *cobra.Command, before, after explain.Set, asJSON bool) error {
	var summary changeSummary
	reached := map[string][]string{}
	for _, name := range union(before, after) {
		explanation := explain.Compare(name, before, after)
		switch explanation.Verdict {
		case "unchanged":
			summary.Unchanged++
			if explanation.Outcome != "" {
				summary.Outcomes = append(summary.Outcomes, explanation)
			}
		case "added":
			summary.Added++
		case "removed":
			summary.Removed++
		case "changed":
			summary.Changed++
			seen := map[string]bool{}
			for _, leaf := range explain.Leaves(explanation.Changes) {
				if text := leaf.Describe(); !seen[text] {
					seen[text] = true
					reached[text] = append(reached[text], name)
				}
			}
		}
	}
	for change, tasks := range reached {
		summary.First = append(summary.First, firstChange{Change: change, Tasks: tasks})
	}
	slices.SortFunc(summary.First, func(a, b firstChange) int {
		if len(a.Tasks) != len(b.Tasks) {
			return len(b.Tasks) - len(a.Tasks)
		}
		return strings.Compare(a.Change, b.Change)
	})
	if asJSON {
		encoder := json.NewEncoder(cmd.OutOrStdout())
		encoder.SetIndent("", "  ")
		return encoder.Encode(summary)
	}
	output := cmd.OutOrStdout()
	fmt.Fprintf(output, "%d keys unchanged, %d changed, %d added, %d removed\n", summary.Unchanged, summary.Changed, summary.Added, summary.Removed)
	for _, first := range summary.First {
		example := first.Tasks[0]
		if len(first.Tasks) > 1 {
			example += fmt.Sprintf(" and %d more", len(first.Tasks)-1)
		}
		fmt.Fprintf(output, "  %s\n    reaches %s\n", first.Change, example)
	}
	for _, explanation := range summary.Outcomes {
		fmt.Fprintf(output, "  %s: %s\n", explanation.Task, explanation.Outcome)
	}
	return nil
}

// Protect terminal output from control sequences in third-party traces.
// JSON encoding already escapes the control characters.
type reportText struct{ io.Writer }

func (w reportText) Write(p []byte) (int, error) {
	clean := strings.Map(func(r rune) rune {
		if r != '\n' && r != '\t' && (unicode.IsControl(r) || unicode.Is(unicode.Bidi_Control, r)) {
			return '�'
		}
		return r
	}, string(p))
	if _, err := io.WriteString(w.Writer, clean); err != nil {
		return 0, err
	}
	return len(p), nil
}

// reportCommand accounts for the time of recorded runs.
func reportCommand() *cobra.Command {
	var asJSON, trials, lanes bool
	var jobs string
	var since time.Duration
	var requests int
	command := &cobra.Command{
		Use:   "report [RUN...]",
		Short: "Account for a run's time: its work by kind, its critical path, and what it left unknown",
		Long: "Read the traces of the named runs, by default this checkout's newest, " +
			"and report the wall time, the time of each kind of work summed over the " +
			"tasks that resolved at once, the actions by class with their processor " +
			"time, and the critical path: the chain of waits and work that decided " +
			"when the last task settled. Executed time is divided into reusable, " +
			"duplicate, failed, cancelled, and abandoned. An interrupted run reports " +
			"the spans it never ended as unknown. Several runs are joined as the jobs " +
			"of one attempt, by the keys they exchanged: the path crosses from a job " +
			"that awaited a product into the job that produced it. A RUN is an ID from " +
			"collider runs, a run directory, or a directory of run directories such as " +
			"a job's downloaded run records. Alternatively, pass one GitHub Actions run URL " +
			"with optional /attempts/N to read available Collider traces. Authentication uses GH_TOKEN, GITHUB_TOKEN or an existing gh login.\n\n" +
			"With --lanes, compare test lanes across the selected runs instead: each lane " +
			"whose tests failed is shown with every other execution of the same lane under " +
			"the same key, on the same role and in the same trust domain, so a failure and " +
			"a pass of one key read as two observations of one lane. Only an execution of " +
			"the tests counts: a reused result, a cancelled, blocked or interrupted lane, " +
			"and a failure outside the tests are listed with why they are no observation. " +
			"Each observation keeps its own result, conditions and log. Here a RUN may " +
			"also be any number of run URLs, each selecting every attempt of its run " +
			"unless it names one, or one https://github.com/OWNER/REPO/tree/BRANCH, which " +
			"selects each retained run of that branch in which a job failed, reads the " +
			"records of the jobs that failed from every attempt of it, and reads beside " +
			"them the run the product store names as the builder of each key that failed " +
			"with no pass among them. Records read from disk form " +
			"one trust domain of their own; records read from GitHub take theirs from " +
			"GitHub's description of the run. Evidence that cannot be read, such as an " +
			"expired record, is listed as unavailable and never counts as a pass. Without " +
			"a RUN it compares every run this checkout retains. In a hosted job the " +
			"comparison is also written to the job's summary. It retries nothing, " +
			"qualifies nothing, and succeeds whatever it finds.",
		RunE: func(cmd *cobra.Command, args []string) error {
			if lanes {
				if trials || cmd.Flags().Changed("jobs") {
					return errors.New("--lanes compares lanes: give it without --trials and --jobs")
				}
				return reportLanes(cmd, args, since, requests, asJSON)
			}
			if cmd.Flags().Changed("since") || cmd.Flags().Changed("requests") {
				return errors.New("--since and --requests bound a lane comparison: give them with --lanes")
			}
			workspace := os.Getenv("BITMEADOW_WORKSPACE_ROOT")
			if len(args) == 0 {
				history, err := execution.History(workspace)
				if err != nil {
					return err
				}
				if len(history) == 0 {
					return errors.New("this checkout has no recorded run")
				}
				args = []string{history[0].ID}
			}
			var runs []trace.Run
			var hosted *actionstrace.Attempt
			output := cmd.OutOrStdout()
			if len(args) == 1 && strings.HasPrefix(args[0], "https://") {
				var err error
				hosted, err = actionstrace.Load(cmd.Context(), args[0], jobs, secrets.github)
				if err != nil {
					return err
				}
				runs = hosted.Runs
				if !asJSON {
					output = reportText{output}
					hosted.Write(output)
				}
				if len(runs) == 0 {
					if trials {
						return errors.New("no traces available to compare")
					}
					if asJSON {
						return json.NewEncoder(cmd.OutOrStdout()).Encode(map[string]any{"github": hosted})
					}
					return nil
				}
				args = nil
			} else if cmd.Flags().Changed("jobs") {
				return errors.New("--jobs requires a single GitHub Actions run URL")
			}
			for _, name := range args {
				directory := recorded(workspace, name)
				if _, err := os.Stat(filepath.Join(directory, trace.File)); err == nil {
					run, err := trace.Load(directory)
					if err != nil {
						return err
					}
					runs = append(runs, run)
					continue
				}
				entries, err := os.ReadDir(directory)
				if err != nil {
					return fmt.Errorf("no run %s: %w", name, err)
				}
				found := false
				for _, entry := range entries {
					if run, err := trace.Load(filepath.Join(directory, entry.Name())); err == nil {
						runs = append(runs, run)
						found = true
					}
				}
				if !found {
					return fmt.Errorf("%s holds no run trace", directory)
				}
			}
			if trials {
				repeated := trace.Repeated(runs)
				if asJSON {
					encoder := json.NewEncoder(cmd.OutOrStdout())
					encoder.SetIndent("", "  ")
					return encoder.Encode(struct {
						trace.Trials
						GitHub *actionstrace.Attempt `json:"github,omitempty"`
					}{repeated, hosted})
				}
				return repeated.Write(output)
			}
			summary := trace.Summarize(runs)
			if asJSON {
				encoder := json.NewEncoder(cmd.OutOrStdout())
				encoder.SetIndent("", "  ")
				return encoder.Encode(struct {
					trace.Summary
					GitHub *actionstrace.Attempt `json:"github,omitempty"`
				}{summary, hosted})
			}
			return summary.Write(output)
		},
	}
	command.Flags().StringVar(&jobs, "jobs", "*", "Match GitHub Actions Collider job names with a shell pattern")
	command.Flags().BoolVar(&asJSON, "json", false, "Print the report as JSON")
	command.Flags().BoolVar(&trials, "trials", false, "Compare the runs as repeated trials of one selection instead of joining them: each measure's median, range, and spread, with a 95th percentile from twenty trials on")
	command.Flags().BoolVar(&lanes, "lanes", false, "Compare test lanes across the runs instead: each lane that failed, beside the other executions of its key")
	command.Flags().DurationVar(&since, "since", 14*24*time.Hour, "With --lanes and a branch, read the runs created within this long; hosted run records are kept fourteen days")
	command.Flags().IntVar(&requests, "requests", 600, "With --lanes and a branch, open no further run once the reading has made this many GitHub requests: the branch's runs stop at five sixths, leaving the older ones unread, and the runs the product store names take the rest")
	return command
}
