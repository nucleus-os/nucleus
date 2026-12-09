package main

import (
	"encoding/json"
	"fmt"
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

func swiftManifestKeyCommand() *cobra.Command {
	var toolchain string
	var explain bool
	command := &cobra.Command{
		Use:   "swift-manifest-key ROLE PACKAGE",
		Short: "Compute a Swift manifest product key for the declared role",
		Args:  cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			key, inputs, err := swiftmanifest.Key(cmd.Context(), os.Getenv("NUCLEUS_WORKSPACE_ROOT"), args[1], args[0], toolchain)
			if err != nil {
				return err
			}
			if explain {
				if _, err := fmt.Fprintln(cmd.ErrOrStderr(), string(inputs)); err != nil {
					return err
				}
			}
			_, err = fmt.Fprintln(cmd.OutOrStdout(), key)
			return err
		},
	}
	command.Flags().StringVar(&toolchain, "toolchain", "", "Declared role toolchain identity")
	command.Flags().BoolVar(&explain, "explain-identity", false, "Print canonical task inputs to stderr")
	return command
}

func swiftClosureCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "swift-closure PLATFORM MANIFEST PRODUCT...",
		Short: "Select Swift target declarations and packages for a product",
		Args:  cobra.MinimumNArgs(3),
		RunE: func(cmd *cobra.Command, args []string) error {
			file, err := os.Open(args[1])
			if err != nil {
				return err
			}
			defer file.Close()
			closure, err := swiftmanifest.ResolveClosure(file, args[0], args[2:])
			if err != nil {
				return err
			}
			return json.NewEncoder(cmd.OutOrStdout()).Encode(closure)
		},
	}
}
