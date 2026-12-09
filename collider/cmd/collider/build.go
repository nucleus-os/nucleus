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
	return resolveCommand(false)
}

// testCommand resolves test tasks like build, narrowed by a test selection
// that enters only those tasks' keys.
func testCommand() *cobra.Command {
	return resolveCommand(true)
}

func resolveCommand(test bool) *cobra.Command {
	var options plan.Options
	var repositoryName, trustedRoot, planPath, subjectsPath string
	var outputs []string
	use, short := "build PATTERN...", "Resolve, build, and publish the tasks whose names match"
	long := "Resolve each matching task and its dependencies in order. A task whose " +
		"product is verified on the registry is a hit. This host executes a miss " +
		"of its own role; a foreign miss names the role that produces it. " +
		"Patterns use shell glob syntax over task names."
	if test {
		use, short = "test LANE...", "Run the test lanes whose names match, reusing passing records"
		long = "Run each test lane whose name, after test., matches a pattern, as " +
			"build resolves tasks: a lane whose passing record is verified for its " +
			"sources, products, and selection is a hit and runs no test. Filters " +
			"and skips use the test tool's syntax and enter only the lanes' keys."
	}
	command := &cobra.Command{
		Use:   use,
		Short: short,
		Long:  long,
		Args:  cobra.MinimumNArgs(1),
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
			patterns := args
			if test {
				// Test tasks live under test.: `collider test core.*`.
				patterns = make([]string, len(args))
				for i, pattern := range args {
					patterns[i] = "test." + pattern
				}
			}
			session, runErr := plan.Run(cmd.Context(), options, catalog.Tasks(), patterns)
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
	if test {
		flags.StringArrayVar(&options.Test.Filters, "filter", nil, "Run only the tests matching this filter (repeatable)")
		flags.StringArrayVar(&options.Test.Skips, "skip", nil, "Skip the tests matching this filter (repeatable)")
	}
	return command
}

func copyFile(from, to string) error {
	data, err := os.ReadFile(from)
	if err != nil {
		return err
	}
	return os.WriteFile(to, data, 0644)
}
