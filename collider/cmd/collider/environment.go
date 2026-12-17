package main

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/environment"
)

func environmentCommand() *cobra.Command {
	command := &cobra.Command{Use: "environment", Short: "Maintain the Linux build environment's pins"}
	pin := &cobra.Command{
		Use:   "pin",
		Short: "Resolve the declared Linux environment against its archive and write its lock",
		Long: "Read " + environment.DeclarationFile + ", fetch the signed index of each suite of " +
			"the dated archive it names, and accept each only under a signature of " +
			environment.KeyringFile + ". Resolve every declared tree's packages and their " +
			"dependencies from the package lists those indices record, and write each package's " +
			"version, path and SHA-256 to " + environment.LockFile + ". A build reads the archive " +
			"through the lock alone, so review the lock's changes as a dependency update.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			workspace := os.Getenv("NUCLEUS_WORKSPACE_ROOT")
			declaration, err := environment.ReadDeclaration(workspace)
			if err != nil {
				return err
			}
			keyring, err := os.ReadFile(filepath.Join(workspace, environment.KeyringFile))
			if err != nil {
				return err
			}
			lock, err := declaration.Resolve(cmd.Context(), keyring, environment.Network{})
			if err != nil {
				return err
			}
			if err := lock.Write(workspace); err != nil {
				return err
			}
			names := make([]string, 0, len(lock.Trees))
			for name := range lock.Trees {
				names = append(names, name)
			}
			slices.Sort(names)
			for _, name := range names {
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
