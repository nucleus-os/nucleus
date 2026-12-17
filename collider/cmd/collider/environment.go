package main

import (
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/environment"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

func environmentCommand() *cobra.Command {
	command := &cobra.Command{Use: "environment", Short: "Maintain the Linux build environment's pins"}
	pin := &cobra.Command{
		Use:   "pin",
		Short: "Resolve the declared Linux environment, assemble its trees and write its lock",
		Long: "Read " + environment.DeclarationFile + ", fetch the signed index of each suite of " +
			"the dated archive it names, and accept each only under a signature of " +
			environment.KeyringFile + ". Resolve every declared tree's packages and their " +
			"dependencies from the package lists those indices record. Then assemble every tree " +
			"of the environment from its pins, the upstream archives of " + role.ToolchainInputs +
			" and the Maven artifacts of " + linuxroot.MavenPins + " among them, and write each " +
			"package's version, path and SHA-256 and each tree's digest to " + environment.LockFile +
			". A task that reads a tree keys on that digest, and a host refuses an assembly " +
			"that differs from it, so review the lock's changes as a dependency update. " +
			"Run it on a Linux host after changing any of those pins.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			workspace := os.Getenv("NUCLEUS_WORKSPACE_ROOT")
			scratch := filepath.Join(workspace, ".nucleus", "environment-pin")
			defer os.RemoveAll(scratch)
			lock, err := environment.Relock(cmd.Context(), workspace, scratch, environment.Network{}, func(tree, digest string) {
				fmt.Fprintf(cmd.OutOrStdout(), "%-24s %s\n", tree, digest)
			})
			if err != nil {
				return err
			}
			if err := lock.Write(workspace); err != nil {
				return err
			}
			for _, name := range slices.Sorted(maps.Keys(lock.Trees)) {
				var size int64
				for _, pin := range lock.Trees[name] {
					size += pin.Size
				}
				fmt.Fprintf(cmd.OutOrStdout(), "%-10s %4d packages  %4d MiB\n", name, len(lock.Trees[name]), size>>20)
			}
			return nil
		},
	}
	command.AddCommand(pin)
	return command
}
