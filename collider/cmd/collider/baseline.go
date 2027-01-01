package main

import (
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/release"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
)

func sdkCommand() *cobra.Command {
	command := &cobra.Command{Use: "sdk", Short: "Review what the checkout changes of the SDK's public interfaces"}
	command.AddCommand(baselineCommand())
	return command
}

// baselineCommand reviews and accepts breaks of a role's interfaces. It is
// no generator: a regeneration would accept a break nobody read.
func baselineCommand() *cobra.Command {
	var options plan.Options
	var repositoryName, trustedRoot string
	var accept bool
	roles := []string{role.Linux, role.MacOS, role.Windows}
	command := &cobra.Command{
		Use:   "baseline ROLE",
		Short: "List what the checkout breaks of a role's accepted SDK interfaces, and accept it",
		Long: "Resolve the role's interface reports as build does, compare them with the baselines in " +
			release.Baselines + " and list each break: a removed or changed declaration, or a removed " +
			"module. Nothing is written without --accept, which replaces the role's baselines with the " +
			"reports and then runs the role's release check where this host owns it. Accepting a break " +
			"is a decision about the SDK's clients, so read the list first. An addition breaks nothing, " +
			"and without a break the baselines stay as they are. Roles: " + strings.Join(roles, ", ") + ".",
		Args:      cobra.ExactArgs(1),
		ValidArgs: roles,
		RunE: func(cmd *cobra.Command, args []string) error {
			ctx, owner := cmd.Context(), args[0]
			if !slices.Contains(roles, owner) {
				return fmt.Errorf("no role %q; the roles are %s", owner, strings.Join(roles, ", "))
			}
			host, err := role.Host()
			if err != nil {
				return err
			}
			options.Workspace = os.Getenv("BITMEADOW_WORKSPACE_ROOT")
			options.Log = cmd.ErrOrStderr()
			if options.Repository, err = productRepository(repositoryName); err != nil {
				return err
			}
			if options.Verifier, err = product.NewVerifier(trustedRoot); err != nil {
				return err
			}
			report := "sdk.surface." + owner
			session, err := plan.Run(ctx, options, catalog.Local(framework.Release, []string{report}), []string{report})
			if session == nil {
				return err
			}
			defer session.Close()
			if err != nil {
				return err
			}
			reports := map[string]string{}
			for _, mode := range []string{"api", "abi"} {
				if reports[mode], err = session.Fetch(ctx, report, mode); err != nil {
					return err
				}
			}
			digester, done, err := hostDigester(ctx, options.Workspace, host, options.Log)
			if err != nil {
				return err
			}
			defer done()
			breaks, err := release.BaselineBreaks(ctx, digester, options.Workspace, owner, reports)
			if err != nil {
				return err
			}
			out := cmd.OutOrStdout()
			if len(breaks) == 0 {
				fmt.Fprintf(out, "%s: breaks nothing, so its baselines stay\n", owner)
				return nil
			}
			fmt.Fprintf(out, "%s breaks:\n", owner)
			for _, text := range breaks {
				fmt.Fprintf(out, "  %s\n", text)
			}
			if !accept {
				fmt.Fprintf(out, "To accept them, run: collider sdk baseline %s --accept\n", owner)
				return nil
			}
			if err := release.AcceptBaselines(options.Workspace, owner, reports); err != nil {
				return err
			}
			fmt.Fprintf(out, "%s: accepted, in %s\n", owner, release.Baselines)
			check := "sdk.release-check." + owner
			if owner != host {
				fmt.Fprintf(out, "%s runs on its own role's host\n", check)
				return nil
			}
			checked, err := plan.Run(ctx, options, catalog.Local(framework.Release, []string{check}), []string{check})
			if checked != nil {
				defer checked.Close()
			}
			if err != nil {
				return err
			}
			fmt.Fprintf(out, "%s passed\n", check)
			return nil
		},
	}
	flags := command.Flags()
	flags.BoolVar(&accept, "accept", false, "Replace the role's baselines with the interfaces the checkout has, breaks included")
	flags.StringVar(&repositoryName, "repository", "ghcr.io/bitmeadowhq/products", "Product repository")
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	return command
}

// hostDigester is the swift-api-digester of the toolchain this host builds
// with, which compares the descriptors of any role, and what lets it go.
func hostDigester(ctx context.Context, workspace, host string, log io.Writer) (string, func(), error) {
	const program = "swift-api-digester"
	switch host {
	case role.Linux:
		toolchain, err := swiftTree(ctx, workspace, log)
		if err != nil {
			return "", nil, err
		}
		return filepath.Join(toolchain.Path, "usr", "bin", program), func() { toolchain.Release() }, nil
	case role.MacOS:
		xcode, err := roleXcode(workspace)
		if err != nil {
			return "", nil, err
		}
		path, err := xcode.Tool(program)
		return path, func() {}, err
	}
	return "", nil, fmt.Errorf("the comparison runs on a %s or %s host", role.Linux, role.MacOS)
}
