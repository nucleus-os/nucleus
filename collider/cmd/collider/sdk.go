package main

import (
	"fmt"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
)

func sdkCommand() *cobra.Command {
	command := &cobra.Command{Use: "sdk", Short: "Work with exported SDK snapshots"}
	command.AddCommand(&cobra.Command{
		Use:   "materialize SNAPSHOT DIRECTORY",
		Short: "Write an exported snapshot as a tagged local SwiftPM repository",
		Args:  cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			version, err := sdkrepo.Materialize(cmd.Context(), args[0], args[1])
			if err != nil {
				return err
			}
			_, err = fmt.Fprintln(cmd.OutOrStdout(), version)
			return err
		},
	})
	return command
}
