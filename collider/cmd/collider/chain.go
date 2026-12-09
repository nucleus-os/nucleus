package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/sdkchain"
)

func sdkChainCommand() *cobra.Command {
	var options sdkchain.Options
	var repositoryName, trustedRoot, planPath, subjectsPath, snapshotPath string
	command := &cobra.Command{
		Use:   "sdk-chain TASK...",
		Short: "Resolve, build, and publish the cross-role SDK dependency chain",
		Long: "Resolve each selected task and its dependencies in order. A task whose " +
			"product is verified on the registry is a hit. This host executes a miss " +
			"of its own role; a foreign miss names the role that produces it.\n\nTasks: " +
			strings.Join(sdkchain.Tasks(), ", "),
		Args: cobra.MinimumNArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			options.Workspace = os.Getenv("NUCLEUS_WORKSPACE_ROOT")
			options.Log = cmd.ErrOrStderr()
			var err error
			if options.Repository, err = productRepository(repositoryName, options.Publish); err != nil {
				return err
			}
			if options.Verifier, err = product.NewVerifier(trustedRoot); err != nil {
				return err
			}
			session, runErr := sdkchain.Run(cmd.Context(), options, args)
			if session == nil {
				return runErr
			}
			defer session.Close()
			if runErr == nil && snapshotPath != "" {
				snapshot, err := session.Fetch(cmd.Context(), "sdk.export", "snapshot")
				if err != nil {
					return err
				}
				version, err := sdk.MaterializeSnapshot(cmd.Context(), snapshot, snapshotPath)
				if err != nil {
					return err
				}
				fmt.Fprintln(cmd.OutOrStdout(), version)
			}
			results := session.Results()
			if planPath != "" {
				data, err := json.MarshalIndent(results, "", "  ")
				if err != nil {
					return err
				}
				if err := os.WriteFile(planPath, append(data, '\n'), 0644); err != nil {
					return err
				}
			}
			if subjectsPath != "" {
				var lines strings.Builder
				for _, result := range results {
					if result.Subject != "" {
						fmt.Fprintf(&lines, "%s  %s:sha256-%s\n", strings.TrimPrefix(result.Subject, "sha256:"), repositoryName, result.Key)
					}
				}
				if err := os.WriteFile(subjectsPath, []byte(lines.String()), 0644); err != nil {
					return err
				}
			}
			if runErr != nil {
				return runErr
			}
			return nil
		},
	}
	flags := command.Flags()
	flags.StringVar(&repositoryName, "repository", "ghcr.io/nucleus-os/products", "Product repository")
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&options.FetchOnly, "fetch-only", false, "Fail instead of executing a miss")
	flags.BoolVar(&options.Publish, "publish", false, "Publish executed results with the registry credentials")
	flags.StringVar(&options.Swift, "swift", "swift", "Swift executable of this host's role")
	flags.StringSliceVar(&options.CheckPlatforms, "check-platform", nil, "Limit sdk.check to these platforms (linux, macos)")
	flags.BoolVar(&options.Explain, "explain-identity", false, "Record each task's canonical inputs in the plan")
	flags.StringVar(&planPath, "plan", "", "Write the resolved plan as JSON")
	flags.StringVar(&subjectsPath, "subjects", "", "Write published manifest digests in checksum format for attestation")
	flags.StringVar(&snapshotPath, "snapshot", "", "Materialize the SDK snapshot repository at this directory")
	return command
}
