package main

import (
	"os"

	"github.com/nucleus-os/nucleus/collider/internal/swiftmanifest"
	"github.com/spf13/cobra"
)

func swiftManifestCommand() *cobra.Command {
	var swift string
	command := &cobra.Command{
		Use:   "swift-manifest PACKAGE",
		Short: "Export normalized SwiftPM declarations for this host",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			return swiftmanifest.Dump(cmd.Context(), os.Getenv("NUCLEUS_WORKSPACE_ROOT"), args[0], swift, cmd.OutOrStdout())
		},
	}
	command.Flags().StringVar(&swift, "swift", "swift", "Swift executable for the owning role")
	return command
}
