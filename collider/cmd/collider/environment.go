package main

import (
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/environment"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
)

func environmentCommand() *cobra.Command {
	command := &cobra.Command{Use: "environment", Short: "Maintain the Linux build environment's pins and trees"}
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
			workspace := os.Getenv("BITMEADOW_WORKSPACE_ROOT")
			scratch := filepath.Join(workspace, ".bitmeadow", "environment-pin")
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
	verify := &cobra.Command{
		Use:   "verify [TREE]...",
		Short: "Assemble the Linux environment's trees from their pins and compare each with the lock",
		Long: "Assemble the named trees, or every tree of the environment, from the checkout's pins, " +
			"each in a directory of its own that is removed again, and require the digest " +
			environment.LockFile + " declares of it. Each pinned file the account lacks is fetched " +
			"from its origin, and a file is used only under the digest that pins it. The account " +
			"keeps those files and no tree, so a host that verified a tree assembles it without its " +
			"origins. A build assembles a tree when a task first reads it and keeps the tree without " +
			"its files, so none needs this first: it shows that every origin still serves its pins, " +
			"and fills the cache of fetched files CI's jobs restore.",
		RunE: func(cmd *cobra.Command, trees []string) error {
			checkout, trees, err := environmentTrees(trees)
			if err != nil {
				return err
			}
			scratch := filepath.Join(checkout.Workspace, ".bitmeadow", "environment-verify")
			defer os.RemoveAll(scratch)
			for _, tree := range trees {
				if err := checkout.Verify(cmd.Context(), tree, scratch); err != nil {
					return err
				}
				digest, err := checkout.Digest(tree)
				if err != nil {
					return err
				}
				fmt.Fprintf(cmd.OutOrStdout(), "%-30s %s\n", tree, digest)
			}
			return nil
		},
	}
	provision := &cobra.Command{
		Use:   "provision [TREE]...",
		Short: "Assemble the Linux environment's trees in this account",
		Long: "Assemble the named trees, or every tree of the environment, in the account's cache from " +
			"the checkout's pins, as a build does when a task first reads one. Each pinned file the " +
			"account lacks is fetched from its origin, and a file is used only under the digest that " +
			"pins it. A tree must assemble to the digest " + environment.LockFile + " declares; the " +
			"account then keeps it without the files it was assembled from, and a tree it already " +
			"holds is left as it is. No build needs this first. It gives a host its trees before the " +
			"host goes offline, and Collider's own tests the trees they skip without.",
		RunE: func(cmd *cobra.Command, trees []string) error {
			checkout, trees, err := environmentTrees(trees)
			if err != nil {
				return err
			}
			out := cmd.OutOrStdout()
			for _, tree := range trees {
				state := "held"
				lease, err := checkout.Provision(cmd.Context(), tree, func() func(error) {
					fmt.Fprintf(out, "%-30s assembling from its pins\n", tree)
					state = "assembled"
					return func(error) {}
				})
				if err != nil {
					return fmt.Errorf("provision %s: %w", tree, err)
				}
				lease.Release()
				fmt.Fprintf(out, "%-30s %s\n", tree, state)
			}
			return nil
		},
	}
	command.AddCommand(pin, verify, provision)
	return command
}

// environmentTrees opens the checkout's environment on the host that
// assembles it and returns the trees a command names, or every tree.
func environmentTrees(named []string) (*environment.Checkout, []string, error) {
	if host, err := role.Host(); err != nil {
		return nil, nil, err
	} else if host != role.Linux {
		return nil, nil, fmt.Errorf("the Linux environment's trees assemble on a Linux host")
	}
	checkout, err := environment.Open(os.Getenv("BITMEADOW_WORKSPACE_ROOT"))
	if err != nil {
		return nil, nil, err
	}
	if len(named) == 0 {
		for _, origin := range environment.Origins() {
			named = append(named, origin.Name)
		}
	}
	return checkout, named, nil
}
