package main

import (
	"encoding/json"
	"os"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/cirun"
)

// outcomeCommand records how each job of one attempt of a hosted run ended,
// once the others have.
func outcomeCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "outcome",
		Short: "Record how the jobs of a hosted run attempt ended",
		Long: "Read the jobs of this attempt and print the attempt's record: each job's " +
			"result, the jobs that did not succeed, those no machine ever took, and " +
			"whether the attempt verified everything hosted CI runs. In a " +
			"GitHub Actions job the report also goes to the job summary. The command " +
			"records and does not judge: a failed job fails its run on its own.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			attempt, err := attemptOfJob("an outcome")
			if err != nil {
				return err
			}
			jobs, err := cirun.Conclusions(cmd.Context(), cirun.ReadClient(secrets.coverage), attempt.run, attempt.attempt)
			if err != nil {
				return err
			}
			outcome := cijobs.Conclude(jobs, os.Getenv("GITHUB_JOB"))
			outcome.Revision, outcome.Run, outcome.Attempt = attempt.revision, attempt.run, attempt.attempt
			if err := summarize(cmd.ErrOrStderr(), outcome.Report); err != nil {
				return err
			}
			encoder := json.NewEncoder(cmd.OutOrStdout())
			encoder.SetIndent("", "  ")
			return encoder.Encode(outcome)
		},
	}
}
