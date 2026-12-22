package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"

	"github.com/spf13/cobra"
	"oras.land/oras-go/v2/registry/remote"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/product"
)

// undeliveredCommand decides what a delivery has to do and fetches it.
func undeliveredCommand() *cobra.Command {
	var trustedRoot, destination string
	var within int
	var githubOutput, combined bool
	command := &cobra.Command{
		Use:   "undelivered",
		Short: "Find the newest qualified revision and what is left to deliver of it",
		Long: "Walk the checkout's history back from its commit, along the first parent, to " +
			"the newest revision at which protected main qualified sdk.release. Read from " +
			"the product store, verifying each proof, whether a version of its package " +
			"is recorded, and print the package a version is due for with the roles " +
			"that must run it first. An older revision is never delivered once a newer " +
			"one qualified. With --fetch, retrieve that package from the store under the " +
			"key the qualification holds. A package whose digest is not the qualified " +
			"one fails. Nothing is planned or built.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			revisions, err := firstParents(cmd.Context(), os.Getenv("NUCLEUS_WORKSPACE_ROOT"), within)
			if err != nil {
				return err
			}
			repository, err := productRepository(productStore)
			if err != nil {
				return err
			}
			verifier, err := product.NewVerifier(trustedRoot)
			if err != nil {
				return err
			}
			records := storeRecords{ctx: cmd.Context(), verifier: verifier, repository: repository}
			next, err := cijobs.NextDelivery(records, revisions, catalog.SDKRelease, sdkRelease(combined), catalog.Hosts)
			if err != nil {
				return err
			}
			if destination != "" && next.Version != nil {
				if err := fetchQualified(cmd.Context(), verifier, repository, *next.Version, destination); err != nil {
					return err
				}
			}
			if err := printJSON(cmd, next); err != nil || !githubOutput {
				return err
			}
			outputs, err := undeliveredOutputs(next)
			if err != nil {
				return err
			}
			return stepOutputs(outputs)
		},
	}
	flags := command.Flags()
	flags.BoolVar(&combined, "combined", false, "Require the combined desktop, Android and Web SDK at the newest desktop-qualified revision")
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.StringVar(&destination, "fetch", "", "Retrieve the undelivered package as this file")
	flags.IntVar(&within, "within", 50, "How many revisions to look back through")
	flags.BoolVar(&githubOutput, "github-output", false, "Also write this step's outputs: the revision, the candidates' roles as a matrix, and the digest of the package, empty when no version is due")
	return command
}

// undeliveredOutputs are what a workflow reads: the candidates as a matrix,
// empty as [], the revision and the digest of the package a version is due
// for.
func undeliveredOutputs(next *cijobs.Undelivered) (map[string]string, error) {
	candidates, err := json.Marshal(next.Candidates)
	if err != nil {
		return nil, err
	}
	release := ""
	if next.Version != nil {
		release = next.Version.Package
	}
	return map[string]string{
		"revision": next.Revision, "candidates": string(candidates), "release": release,
	}, nil
}

// fetchQualified retrieves a qualified release's package from the store
// under the key its qualification holds, and requires the digest it names.
func fetchQualified(ctx context.Context, verifier *product.Verifier, repository *remote.Repository, pkg cijobs.Qualified, destination string) error {
	stored, err := verifier.Lookup(ctx, repository, pkg.Key)
	if err != nil {
		return fmt.Errorf("find the package of %s: %w", pkg.Release, err)
	}
	for _, output := range stored.Outputs {
		if output.Digest.String() == pkg.Package {
			if err := product.MaterializeCached(ctx, repository, output, destination); err != nil {
				return fmt.Errorf("fetch the package of %s: %w", pkg.Release, err)
			}
			return nil
		}
	}
	return fmt.Errorf("the store holds no %s for %s, as its qualification names it", pkg.Package, pkg.Release)
}

// firstParents lists a checkout's commit and the ones before it along the
// first parent, newest first.
func firstParents(ctx context.Context, workspace string, count int) ([]string, error) {
	command := exec.CommandContext(ctx, "git", "-C", workspace, "rev-list", "--first-parent", "--max-count="+strconv.Itoa(count), "HEAD")
	out, err := command.Output()
	if err != nil {
		return nil, fmt.Errorf("read the checkout's history: %w", err)
	}
	return strings.Fields(string(out)), nil
}
