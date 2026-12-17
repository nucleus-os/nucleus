package main

import (
	"compress/gzip"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/cirun"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/product"
)

// jobsCommand plans a hosted run: which jobs have work, and the key of every
// task, which each job must derive alike.
func jobsCommand() *cobra.Command {
	var trustedRoot string
	var githubOutput bool
	command := &cobra.Command{
		Use:   "jobs",
		Short: "Divide the hosted tasks with work among a run's jobs",
		Long: "Plan every task hosted CI runs without executing, and print the jobs that " +
			"have work, each with its runner and its tasks, with the key of every task " +
			"this host derived, the jobs that repeat what the run builds of what it " +
			"releases, and the jobs of a sweep, which repeat every product the store " +
			"holds. A reproduction job also repeats a product a release reuses when " +
			"the store records no reproduction of it. The hosted availability policy, " +
			cijobs.PolicyPath + ", suspends targets and runner roles: coverage reports " +
			"each hosted task the run leaves outstanding, suspended by the policy or " +
			"blocked on a product no available role produces, checks the roles whose " +
			"own checks run, probes the suspended roles, and releases what the run may " +
			"publish and what it holds. With --github-output, also write the step " +
			"outputs jobs, shares, reproduce, sweep, checks, probes, releases and keys.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			options := plan.HostedPlan()
			options.Workspace = os.Getenv("NUCLEUS_WORKSPACE_ROOT")
			options.Log = cmd.ErrOrStderr()
			// A policy the run cannot act on exactly stops it before it plans.
			policy, err := cijobs.LoadPolicy(options.Workspace, catalog.Hosts)
			if err != nil {
				return err
			}
			availability := cijobs.Availability{Hosts: catalog.Hosts, Policy: policy}
			if options.Repository, err = productRepository("ghcr.io/nucleus-os/products"); err != nil {
				return err
			}
			if options.Verifier, err = product.NewVerifier(trustedRoot); err != nil {
				return err
			}
			if githubOutput && os.Getenv("GITHUB_STEP_SUMMARY") != "" {
				// Observe alongside planning. A slow baseline service can
				// never delay a build or turn an unknown scope into a skip.
				ctx, cancel := context.WithTimeout(cmd.Context(), 20*time.Second)
				defer cancel()
				type observation struct {
					coverage cirun.Coverage
					err      error
				}
				results := make(chan observation, 1)
				go func() {
					coverage, err := cirun.CheckCoverage(ctx, cirun.ReadClient(os.Getenv("COLLIDER_COVERAGE_TOKEN")), options.Workspace)
					results <- observation{coverage, err}
				}()
				defer func() {
					file, err := os.OpenFile(os.Getenv("GITHUB_STEP_SUMMARY"), os.O_APPEND|os.O_WRONLY, 0)
					if err != nil {
						return
					}
					defer file.Close()
					var coverage cirun.Coverage
					select {
					case result := <-results:
						if result.err != nil {
							fmt.Fprintf(cmd.ErrOrStderr(), "check selection requires full verification: %v\n", result.err)
						} else {
							coverage = result.coverage
						}
					default:
						fmt.Fprintln(cmd.ErrOrStderr(), "check selection requires full verification: coverage not ready when planning finished")
					}
					cijobs.ReportCheckScope(io.MultiWriter(file, cmd.ErrOrStderr()), coverage)
				}()
			}
			tasks := catalog.Tasks(framework.Release)
			var hosted []string
			for _, t := range tasks {
				if t.Hardware == "" {
					hosted = append(hosted, t.Name)
				}
			}
			session, err := plan.Run(cmd.Context(), options, tasks, hosted)
			if session == nil || err != nil {
				return err
			}
			defer session.Close()
			results := session.Results()
			selection, err := cijobs.Select(tasks, results, availability)
			if err != nil {
				return err
			}
			decided := hostedPlan{Coverage: selection.Coverage(), Checks: selection.Available(), Probes: selection.Probes(), Keys: map[string]string{}}
			if decided.Releases, err = selection.Releases(catalog.Releases); err != nil {
				return err
			}
			reportCoverage(cmd.ErrOrStderr(), decided.Coverage, decided.Releases)
			if decided.Jobs, err = selection.Divide(); err != nil {
				return err
			}
			if err := cijobs.Budget(decided.Jobs, tasks); err != nil {
				return err
			}
			reused, err := selection.Reused(catalog.Releases)
			if err != nil {
				return err
			}
			proven, err := reproductions(cmd.Context(), reused, session.Stored, func(ctx context.Context, stored product.Metadata) (bool, error) {
				return options.Verifier.Reproduced(ctx, options.Repository, stored)
			})
			if err != nil {
				return err
			}
			if decided.Reproduce, err = selection.Reproduce(catalog.Releases, proven); err != nil {
				return err
			}
			if decided.Sweep, err = selection.Sweep(); err != nil {
				return err
			}
			for _, result := range results {
				if result.Key != "" && !result.Local {
					decided.Keys[result.Task] = result.Key
				}
			}
			decided.Jobs, decided.Reproduce, decided.Sweep = listed(decided.Jobs), listed(decided.Reproduce), listed(decided.Sweep)
			encoder := json.NewEncoder(cmd.OutOrStdout())
			encoder.SetIndent("", "  ")
			if err := encoder.Encode(decided); err != nil || !githubOutput {
				return err
			}
			if decided.partial() {
				// The run's page shows an annotation before any job's log.
				outstanding := len(decided.Coverage.Suspended) + len(decided.Coverage.Blocked)
				fmt.Fprintf(cmd.ErrOrStderr(), "::warning title=Partial hosted coverage::%d of %d hosted tasks are outstanding and %d of %d releases are held; the plan's summary names each.\n",
					outstanding, decided.Coverage.Selected+outstanding, len(decided.Releases)-len(decided.publishable()), len(decided.Releases))
			}
			if summary := os.Getenv("GITHUB_STEP_SUMMARY"); summary != "" && decided.partial() {
				file, err := os.OpenFile(summary, os.O_APPEND|os.O_WRONLY, 0)
				if err != nil {
					return fmt.Errorf("open GITHUB_STEP_SUMMARY: %w", err)
				}
				reportCoverage(file, decided.Coverage, decided.Releases)
				if err := file.Close(); err != nil {
					return err
				}
			}
			file, err := os.OpenFile(os.Getenv("GITHUB_OUTPUT"), os.O_WRONLY|os.O_APPEND, 0)
			if err != nil {
				return fmt.Errorf("open GITHUB_OUTPUT: %w", err)
			}
			defer file.Close()
			return writeOutputs(file, decided)
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&githubOutput, "github-output", false, "Also write the plan as this step's outputs, and its partial coverage to the job summary")
	return command
}

// hostedPlan is what collider ci jobs decides for one run: the jobs with
// work, what is repeated before a release, the sweep, every key, and what
// the availability policy makes of the run. Checks are the roles whose own
// checks run, Probes the suspended roles a run only looks at, and Releases
// what it may publish.
type hostedPlan struct {
	Jobs      []cijobs.Job      `json:"jobs"`
	Reproduce []cijobs.Job      `json:"reproduce"`
	Sweep     []cijobs.Job      `json:"sweep"`
	Keys      map[string]string `json:"keys"`
	Coverage  cijobs.Coverage   `json:"coverage"`
	Checks    []cijobs.Host     `json:"checks"`
	Probes    []cijobs.Probe    `json:"probes"`
	Releases  []cijobs.Release  `json:"releases"`
}

// partial reports whether the run leaves any hosted task or release out.
func (decided hostedPlan) partial() bool {
	return len(decided.Coverage.Suspended)+len(decided.Coverage.Blocked) > 0 ||
		slices.ContainsFunc(decided.Releases, func(release cijobs.Release) bool { return release.Held != "" })
}

// publishable names the releases the run may publish.
func (decided hostedPlan) publishable() []string {
	names := []string{}
	for _, release := range decided.Releases {
		if release.Held == "" {
			names = append(names, release.Name)
		}
	}
	return names
}

// reproductions asks the store, for each reused product a release reads,
// whether its reproduction is recorded. stored gives the product the plan
// verified for a task.
func reproductions(ctx context.Context, reused []string, stored func(string) (product.Metadata, bool),
	recorded func(context.Context, product.Metadata) (bool, error)) (map[string]bool, error) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	var (
		mu      sync.Mutex
		pending sync.WaitGroup
		failure error
	)
	proven := make(map[string]bool, len(reused))
	slots := make(chan struct{}, 16)
	for _, name := range reused {
		metadata, found := stored(name)
		if !found {
			failure = fmt.Errorf("the plan reuses %s and holds no product for it", name)
			break
		}
		slots <- struct{}{}
		pending.Go(func() {
			defer func() { <-slots }()
			ok, err := recorded(ctx, metadata)
			mu.Lock()
			defer mu.Unlock()
			if err != nil && failure == nil {
				failure = fmt.Errorf("look up the reproduction of %s: %w", name, err)
				cancel()
			}
			proven[name] = ok
		})
	}
	pending.Wait()
	return proven, failure
}

// reportCoverage writes what the run verifies of the hosted catalog and what
// it leaves outstanding: each suspension with what it takes out, each
// blocked task with the path to the producer the run cannot have, and each
// release the run does not publish.
func reportCoverage(w io.Writer, coverage cijobs.Coverage, releases []cijobs.Release) {
	held := func() {
		for _, release := range releases {
			if release.Held != "" {
				fmt.Fprintf(w, "- held: %s is not published. %s\n", release.Name, release.Held)
			}
		}
	}
	outstanding := len(coverage.Suspended) + len(coverage.Blocked)
	if outstanding == 0 {
		fmt.Fprintf(w, "Hosted coverage: all %d hosted tasks are selected.\n", coverage.Selected)
		held()
		return
	}
	defer fmt.Fprintln(w)
	defer held()
	fmt.Fprintf(w, "### Partial hosted coverage\n\n%d of %d hosted tasks are selected; %d are suspended and %d blocked.\n\n",
		coverage.Selected, coverage.Selected+outstanding, len(coverage.Suspended), len(coverage.Blocked))
	suspended := map[string]int{}
	for _, root := range coverage.Suspended {
		suspended[root.Reason]++
	}
	for _, entry := range coverage.Suspensions {
		fmt.Fprintf(w, "- %s (%d tasks outstanding). Owner: %s. Resumes when: %s\n",
			entry.Statement(), suspended[entry.Statement()], entry.Owner, entry.Resume)
	}
	// One line for each producer the run cannot have, with the tasks that
	// wait on it and the path of the first.
	type stop struct {
		producer string
		first    cijobs.Root
		count    int
	}
	var stops []*stop
	byProducer := map[string]*stop{}
	for _, root := range coverage.Blocked {
		producer := root.Path[len(root.Path)-1]
		found, ok := byProducer[producer]
		if !ok {
			found = &stop{producer: producer, first: root}
			byProducer[producer] = found
			stops = append(stops, found)
		}
		found.count++
	}
	const shown = 20
	for index, found := range stops {
		if index == shown {
			fmt.Fprintf(w, "- and %d more missing producers\n", len(stops)-shown)
			break
		}
		fmt.Fprintf(w, "- blocked: %s (%d tasks, such as %s). %s\n", found.producer, found.count, strings.Join(found.first.Path, " → "), found.first.Reason)
	}
}

// listed is jobs as a list a workflow can read: it tells an empty matrix
// from a missing output by "[]".
func listed(jobs []cijobs.Job) []cijobs.Job {
	if jobs == nil {
		return []cijobs.Job{}
	}
	return jobs
}

// writeOutputs writes the plan as a step's outputs, each a matrix or a list
// a workflow reads: the jobs, their registry shares, the reproduction and
// sweep jobs, the roles whose own checks run, the suspended roles to probe,
// the releases the run may publish, and the keys. The products action
// receives keys in one environment variable. The full JSON exceeds Linux's
// per-string limit, so compress it for transit.
func writeOutputs(output io.Writer, decided hostedPlan) error {
	var text strings.Builder
	shares := map[string]int{}
	for _, job := range decided.Jobs {
		shares[job.Name] = job.RequestsPerMinute
	}
	checks, probes := decided.Checks, decided.Probes
	if checks == nil {
		checks = []cijobs.Host{}
	}
	if probes == nil {
		probes = []cijobs.Probe{}
	}
	for _, entry := range []struct {
		name  string
		value any
	}{
		{"jobs", listed(decided.Jobs)}, {"shares", shares}, {"reproduce", listed(decided.Reproduce)}, {"sweep", listed(decided.Sweep)},
		{"checks", checks}, {"probes", probes}, {"releases", decided.publishable()},
	} {
		text.WriteString(entry.name + "=")
		if err := json.NewEncoder(&text).Encode(entry.value); err != nil {
			return err
		}
	}
	text.WriteString("keys=")
	encoded := base64.NewEncoder(base64.StdEncoding, &text)
	compressed := gzip.NewWriter(encoded)
	if err := json.NewEncoder(compressed).Encode(decided.Keys); err != nil {
		return err
	}
	if err := compressed.Close(); err != nil {
		return err
	}
	if err := encoded.Close(); err != nil {
		return err
	}
	text.WriteByte('\n')
	_, err := io.WriteString(output, text.String())
	return err
}
