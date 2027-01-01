package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/execution"
	"github.com/spf13/cobra"
)

func runsCommand() *cobra.Command {
	var asJSON bool
	command := &cobra.Command{
		Use:   "runs",
		Short: "List recent Collider runs, with each run's failed and blocked tasks",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			runs, err := execution.History(os.Getenv("BITMEADOW_WORKSPACE_ROOT"))
			if err != nil {
				return err
			}
			if asJSON {
				return json.NewEncoder(cmd.OutOrStdout()).Encode(runs)
			}
			for _, run := range runs {
				fmt.Fprintf(cmd.OutOrStdout(), "%s\t%s\n", run.ID, run.State)
				for _, outcome := range run.Outcomes {
					why := outcome.Error
					if outcome.State == "blocked" {
						why = "by " + strings.Join(outcome.Causes, ", ")
					}
					fmt.Fprintf(cmd.OutOrStdout(), "  %s %s: %s\n", outcome.Task, outcome.State, why)
				}
			}
			return nil
		},
	}
	command.Flags().BoolVar(&asJSON, "json", false, "Print run records as JSON")
	return command
}

func logsCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "logs RUN TASK",
		Short: "Print a recorded task log",
		Args:  cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			log, err := execution.OpenLog(os.Getenv("BITMEADOW_WORKSPACE_ROOT"), args[0], args[1])
			if err != nil {
				return err
			}
			defer log.Close()
			_, err = io.Copy(cmd.OutOrStdout(), log)
			return err
		},
	}
}
