package main

import (
	"encoding/json"
	"fmt"
	"os"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/cirun"
)

// outcomeCommand records one attempt of a hosted run once its other jobs
// have ended: what the plan left out, and how each job ended.
func outcomeCommand() *cobra.Command {
	var planPath string
	command := &cobra.Command{
		Use:   "outcome",
		Short: "Record what a hosted run attempt planned and how its jobs ended",
		Long: "Read the plan collider ci jobs printed for this run and the jobs of this " +
			"attempt, and print the attempt's record: the suspensions in force, the " +
			"hosted tasks selected, suspended and blocked, the releases held, each job's " +
			"result, and whether the attempt verified everything hosted CI runs. In a " +
			"GitHub Actions job the report also goes to the job summary. The command " +
			"records and does not judge: a failed job fails its run on its own.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			data, err := os.ReadFile(planPath)
			if err != nil {
				return err
			}
			var decided hostedPlan
			if err := json.Unmarshal(data, &decided); err != nil {
				return fmt.Errorf("read %s: %w", planPath, err)
			}
			attempt, err := attemptOfJob("an outcome")
			if err != nil {
				return err
			}
			jobs, err := cirun.Conclusions(cmd.Context(), cirun.ReadClient(os.Getenv("COLLIDER_COVERAGE_TOKEN")), attempt.run, attempt.attempt)
			if err != nil {
				return err
			}
			outcome := cijobs.Conclude(decided.Coverage, decided.Releases, jobs, os.Getenv("GITHUB_JOB"))
			outcome.Revision, outcome.Run, outcome.Attempt = attempt.revision, attempt.run, attempt.attempt
			if err := summarize(cmd.ErrOrStderr(), outcome.Report); err != nil {
				return err
			}
			encoder := json.NewEncoder(cmd.OutOrStdout())
			encoder.SetIndent("", "  ")
			return encoder.Encode(outcome)
		},
	}
	command.Flags().StringVar(&planPath, "plan", "", "The plan collider ci jobs printed for this run")
	_ = command.MarkFlagRequired("plan")
	return command
}
