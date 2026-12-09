package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/product"
)

func buildCommand() *cobra.Command {
	var options plan.Options
	var repositoryName, trustedRoot, planPath, subjectsPath string
	var outputs []string
	command := &cobra.Command{
		Use:   "build PATTERN...",
		Short: "Resolve, build, and publish the tasks whose names match",
		Long: "Resolve each matching task and its dependencies in order. A task whose " +
			"product is verified on the registry is a hit. This host executes a miss " +
			"of its own role; a foreign miss names the role that produces it. " +
			"Patterns use shell glob syntax over task names.",
		Args: cobra.MinimumNArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			options.Workspace = os.Getenv("NUCLEUS_WORKSPACE_ROOT")
			options.Log = cmd.ErrOrStderr()
			requested := make(map[string]string, len(outputs))
			for _, output := range outputs {
				slot, path, ok := strings.Cut(output, "=")
				if !ok || !strings.Contains(slot, ":") || path == "" {
					return fmt.Errorf("expected --output TASK:SLOT=PATH, got %q", output)
				}
				requested[slot] = path
			}
			var err error
			if options.Repository, err = productRepository(repositoryName, options.Publish); err != nil {
				return err
			}
			if options.Verifier, err = product.NewVerifier(trustedRoot); err != nil {
				return err
			}
			session, runErr := plan.Run(cmd.Context(), options, catalog.Tasks(), args)
			if session == nil {
				return runErr
			}
			defer session.Close()
			if runErr == nil {
				for slot, path := range requested {
					name, slot, _ := strings.Cut(slot, ":")
					local, err := session.Fetch(cmd.Context(), name, slot)
					if err != nil {
						return err
					}
					if err := copyFile(local, path); err != nil {
						return err
					}
				}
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
			return runErr
		},
	}
	flags := command.Flags()
	flags.StringVar(&repositoryName, "repository", "ghcr.io/nucleus-os/products", "Product repository")
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&options.FetchOnly, "fetch-only", false, "Fail instead of executing a miss")
	flags.BoolVar(&options.Reproduce, "reproduce", false, "Re-execute this host's selected tasks and require their outputs to match the stored products")
	flags.BoolVar(&options.Publish, "publish", false, "Publish executed results with the registry credentials")
	flags.BoolVar(&options.Explain, "explain-identity", false, "Record each task's canonical inputs in the plan")
	flags.StringVar(&planPath, "plan", "", "Write the resolved plan as JSON")
	flags.StringVar(&subjectsPath, "subjects", "", "Write published manifest digests in checksum format for attestation")
	flags.StringArrayVar(&outputs, "output", nil, "Copy a resolved output to a path (TASK:SLOT=PATH)")
	command.MarkFlagsMutuallyExclusive("fetch-only", "reproduce", "publish")
	return command
}

func copyFile(from, to string) error {
	data, err := os.ReadFile(from)
	if err != nil {
		return err
	}
	return os.WriteFile(to, data, 0644)
}
