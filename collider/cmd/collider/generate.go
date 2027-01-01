package main

import (
	"fmt"
	"os"
	"slices"
	"strings"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/generated"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
)

func generateCommand() *cobra.Command {
	var options plan.Options
	var repositoryName, trustedRoot string
	names := make([]string, len(catalog.Generators), len(catalog.Generators)+1)
	for i, g := range catalog.Generators {
		names[i] = g.Name
	}
	// The Collider skill renders from this binary's own command tree, so it
	// is no task: its inputs are the program that runs it.
	names = append(names, "collider-skill")
	command := &cobra.Command{
		Use:   "generate NAME...",
		Short: "Write generated sources into the checkout",
		Long: "Resolve each named generator's task as build does, then make the committed " +
			"files under its roots exactly what it generates: changed files are " +
			"rewritten, files it no longer generates are removed, and untracked files " +
			"are left alone. Its generated-source check then accepts the checkout. " +
			"Generators: " + strings.Join(names, ", ") + ".",
		Args:      cobra.MinimumNArgs(1),
		ValidArgs: names,
		RunE: func(cmd *cobra.Command, args []string) error {
			var selected []generated.Generator
			skill := false
			for _, name := range args {
				if name == "collider-skill" {
					skill = true
					continue
				}
				index := slices.IndexFunc(catalog.Generators, func(g generated.Generator) bool { return g.Name == name })
				if index < 0 {
					return fmt.Errorf("no generator %q; the generators are %s", name, strings.Join(names, ", "))
				}
				selected = append(selected, catalog.Generators[index])
			}
			options.Workspace = os.Getenv("BITMEADOW_WORKSPACE_ROOT")
			if skill {
				if err := writeSkill(options.Workspace, renderSkill(cmd.Root())); err != nil {
					return err
				}
				fmt.Fprintf(cmd.OutOrStdout(), "collider-skill: wrote %s\n", skillRoot)
				if len(selected) == 0 {
					return nil
				}
			}
			options.Log = cmd.ErrOrStderr()
			var err error
			if options.Repository, err = productRepository(repositoryName); err != nil {
				return err
			}
			if options.Verifier, err = product.NewVerifier(trustedRoot); err != nil {
				return err
			}
			producers := make([]string, len(selected))
			for i, g := range selected {
				producers[i] = g.Producer
			}
			session, err := plan.Run(cmd.Context(), options, catalog.Tasks(framework.Release), producers)
			if session == nil {
				return err
			}
			defer session.Close()
			if err != nil {
				return err
			}
			for _, g := range selected {
				tree, err := session.Fetch(cmd.Context(), g.Producer, "tree")
				if err != nil {
					return err
				}
				if err := g.Write(cmd.Context(), options.Workspace, tree); err != nil {
					return err
				}
				fmt.Fprintf(cmd.OutOrStdout(), "%s: wrote %s\n", g.Name, strings.Join(g.Roots, ", "))
			}
			return nil
		},
	}
	flags := command.Flags()
	flags.StringVar(&repositoryName, "repository", "ghcr.io/bitmeadowhq/products", "Product repository")
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	return command
}
