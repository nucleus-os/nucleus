package main

import (
	"context"
	"os"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/bsp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// bspCommand serves the frameworks to an editor over the Build Server
// Protocol on standard input and output. The checkout's .bsp/collider.json
// tells SourceKit-LSP to start it.
func bspCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "bsp",
		Short: "Serve this host's frameworks to SourceKit-LSP over the Build Server Protocol",
		Long: "Answer an editor's Build Server Protocol requests on standard input and output. " +
			"Each module of this host's release configuration is a target; preparing one resolves " +
			"its dependencies as build would, and each source's compiler arguments are the ones " +
			"its compile passes. SourceKit-LSP starts it through .bsp/collider.json.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			workspace := os.Getenv("BITMEADOW_WORKSPACE_ROOT")
			host, err := role.Host()
			if err != nil {
				return err
			}
			build, err := catalog.EditorBuild(host)
			if err != nil {
				return err
			}
			repository, err := productRepository("ghcr.io/bitmeadowhq/products")
			if err != nil {
				return err
			}
			verifier, err := product.NewVerifier("")
			if err != nil {
				return err
			}
			log := cmd.ErrOrStderr()
			// The editor runs the toolchain the arguments name for as long
			// as it asks for them.
			var tree string
			if host == role.Linux {
				toolchain, err := swiftTree(cmd.Context(), workspace, log)
				if err != nil {
					return err
				}
				defer toolchain.Release()
				tree = toolchain.Path
			}
			resolve := func(ctx context.Context, patterns []string) (*task.Env, func(), error) {
				options := plan.Options{Workspace: workspace, Log: log, Repository: repository, Verifier: verifier}
				session, err := plan.Run(ctx, options, catalog.Tasks(framework.Release), patterns)
				if session == nil {
					return nil, nil, err
				}
				if err != nil {
					session.Close()
					return nil, nil, err
				}
				return session.Env(), func() { session.Close() }, nil
			}
			baseline, err := role.Load(workspace)
			if err != nil {
				return err
			}
			server := &bsp.Server{Build: build, Workspace: workspace, Tree: tree, Xcode: baseline.MacOS.Xcode, Resolve: resolve, Log: log}
			return server.Serve(cmd.Context(), cmd.InOrStdin(), cmd.OutOrStdout())
		},
	}
}
