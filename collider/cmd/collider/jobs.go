package main

import (
	"compress/gzip"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strings"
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
			"holds. The hosted availability policy, " + cijobs.PolicyPath + ", suspends " +
			"targets and runner roles: coverage reports each hosted task the run " +
			"leaves outstanding, suspended by the policy or blocked on a product no " +
			"available role produces. With --github-output, write the step outputs " +
			"jobs, reproduce, sweep and keys.",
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
			coverage := selection.Coverage()
			reportCoverage(cmd.ErrOrStderr(), coverage)
			jobs, err := selection.Divide()
			if err != nil {
				return err
			}
			if err := cijobs.Budget(jobs, tasks); err != nil {
				return err
			}
			reproduce, err := selection.Reproduce(catalog.Releases)
			if err != nil {
				return err
			}
			sweep, err := selection.Sweep()
			if err != nil {
				return err
			}
			keys := make(map[string]string)
			for _, result := range results {
				if result.Key != "" && !result.Local {
					keys[result.Task] = result.Key
				}
			}
			if !githubOutput {
				encoder := json.NewEncoder(cmd.OutOrStdout())
				encoder.SetIndent("", "  ")
				return encoder.Encode(map[string]any{
					"jobs": listed(jobs), "reproduce": listed(reproduce), "sweep": listed(sweep), "keys": keys,
					"coverage": coverage,
				})
			}
			if summary := os.Getenv("GITHUB_STEP_SUMMARY"); summary != "" && len(coverage.Suspended)+len(coverage.Blocked) > 0 {
				file, err := os.OpenFile(summary, os.O_APPEND|os.O_WRONLY, 0)
				if err != nil {
					return fmt.Errorf("open GITHUB_STEP_SUMMARY: %w", err)
				}
				reportCoverage(file, coverage)
				if err := file.Close(); err != nil {
					return err
				}
			}
			file, err := os.OpenFile(os.Getenv("GITHUB_OUTPUT"), os.O_WRONLY|os.O_APPEND, 0)
			if err != nil {
				return fmt.Errorf("open GITHUB_OUTPUT: %w", err)
			}
			defer file.Close()
			return writeOutputs(file, jobs, reproduce, sweep, keys)
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&githubOutput, "github-output", false, "Write the plan as this step's outputs")
	return command
}

// reportCoverage writes what the run verifies of the hosted catalog and what
// it leaves outstanding: each suspension with what it takes out, and each
// blocked task with the path to the producer the run cannot have.
func reportCoverage(w io.Writer, coverage cijobs.Coverage) {
	outstanding := len(coverage.Suspended) + len(coverage.Blocked)
	if outstanding == 0 {
		fmt.Fprintf(w, "Hosted coverage: all %d hosted tasks are selected.\n", coverage.Selected)
		return
	}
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
	fmt.Fprintln(w)
}

// listed is jobs as a list a workflow can read: it tells an empty matrix
// from a missing output by "[]".
func listed(jobs []cijobs.Job) []cijobs.Job {
	if jobs == nil {
		return []cijobs.Job{}
	}
	return jobs
}

// The products action receives keys in one environment variable. The
// full JSON exceeds Linux's per-string limit, so compress it for transit.
func writeOutputs(output io.Writer, jobs, reproduce, sweep []cijobs.Job, keys map[string]string) error {
	var text strings.Builder
	text.WriteString("jobs=")
	if err := json.NewEncoder(&text).Encode(listed(jobs)); err != nil {
		return err
	}
	shares := map[string]int{}
	for _, job := range jobs {
		shares[job.Name] = job.RequestsPerMinute
	}
	text.WriteString("shares=")
	if err := json.NewEncoder(&text).Encode(shares); err != nil {
		return err
	}
	text.WriteString("reproduce=")
	if err := json.NewEncoder(&text).Encode(listed(reproduce)); err != nil {
		return err
	}
	text.WriteString("sweep=")
	if err := json.NewEncoder(&text).Encode(listed(sweep)); err != nil {
		return err
	}
	text.WriteString("keys=")
	encoded := base64.NewEncoder(base64.StdEncoding, &text)
	compressed := gzip.NewWriter(encoded)
	if err := json.NewEncoder(compressed).Encode(keys); err != nil {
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
