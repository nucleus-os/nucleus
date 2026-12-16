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
			"holds. With --github-output, write them as the step outputs jobs, " +
			"reproduce, sweep and keys.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			options := plan.HostedPlan()
			options.Workspace = os.Getenv("NUCLEUS_WORKSPACE_ROOT")
			options.Log = cmd.ErrOrStderr()
			var err error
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
			jobs, err := cijobs.Divide(tasks, results)
			if err != nil {
				return err
			}
			if err := cijobs.Budget(jobs, tasks); err != nil {
				return err
			}
			reproduce, err := cijobs.Reproduce(tasks, results, catalog.Releases)
			if err != nil {
				return err
			}
			sweep, err := cijobs.Sweep(tasks, results)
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
				})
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
