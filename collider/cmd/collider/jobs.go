package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/product"
)

// jobsCommand plans a hosted run: which jobs have work, and the key of every
// task, which each job must derive alike.
func jobsCommand() *cobra.Command {
	var trustedRoot string
	var waves int
	var githubOutput bool
	command := &cobra.Command{
		Use:   "jobs",
		Short: "Divide the hosted tasks with work among a run's jobs",
		Long: "Plan every task hosted CI runs without executing, and print the jobs that " +
			"have work, each with its runner, its tasks, and its wave, with the key of " +
			"every task this host derived. With --github-output, write them as the step " +
			"outputs jobs, wave-1 to wave-N, and keys.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			options := plan.Options{Workspace: os.Getenv("NUCLEUS_WORKSPACE_ROOT"), Log: cmd.ErrOrStderr(), DryRun: true}
			var err error
			if options.Repository, err = productRepository("ghcr.io/nucleus-os/products", false); err != nil {
				return err
			}
			if options.Verifier, err = product.NewVerifier(trustedRoot); err != nil {
				return err
			}
			tasks := catalog.Tasks()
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
			keys := make(map[string]string)
			for _, result := range results {
				if result.Key != "" && !result.Local {
					keys[result.Task] = result.Key
				}
			}
			if !githubOutput {
				encoder := json.NewEncoder(cmd.OutOrStdout())
				encoder.SetIndent("", "  ")
				return encoder.Encode(map[string]any{"jobs": jobs, "keys": keys})
			}
			file, err := os.OpenFile(os.Getenv("GITHUB_OUTPUT"), os.O_WRONLY|os.O_APPEND, 0)
			if err != nil {
				return fmt.Errorf("open GITHUB_OUTPUT: %w", err)
			}
			defer file.Close()
			return writeOutputs(file, jobs, keys, waves)
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.IntVar(&waves, "waves", 3, "The waves the workflow runs jobs in when they cannot await")
	flags.BoolVar(&githubOutput, "github-output", false, "Write the plan as this step's outputs")
	return command
}

// writeOutputs writes each output as one line of JSON.
func writeOutputs(output io.Writer, jobs []cijobs.Job, keys map[string]string, waves int) error {
	byWave := make([][]cijobs.Job, waves)
	for _, job := range jobs {
		if job.Wave > waves {
			return fmt.Errorf("%s runs in wave %d, after the workflow's %d", job.Name, job.Wave, waves)
		}
		byWave[job.Wave-1] = append(byWave[job.Wave-1], job)
	}
	var text strings.Builder
	line := func(name string, value any) error {
		data, err := json.Marshal(value)
		if err != nil {
			return err
		}
		fmt.Fprintf(&text, "%s=%s\n", name, data)
		return nil
	}
	if jobs == nil {
		jobs = []cijobs.Job{}
	}
	if err := line("jobs", jobs); err != nil {
		return err
	}
	for index, wave := range byWave {
		if wave == nil {
			wave = []cijobs.Job{}
		}
		if err := line(fmt.Sprintf("wave-%d", index+1), wave); err != nil {
			return err
		}
	}
	if err := line("keys", keys); err != nil {
		return err
	}
	_, err := io.WriteString(output, text.String())
	return err
}
