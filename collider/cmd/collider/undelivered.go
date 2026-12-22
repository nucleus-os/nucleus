package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strconv"
	"strings"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/release"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
)

// A contents is the platforms a version is asked to carry, and those it is
// asked to leave out with the reason its notes tell.
type contents struct {
	without []string
	reason  string
}

// leavingOut declares the flag that names what a version leaves out.
func (asked *contents) leavingOut(command *cobra.Command) {
	command.Flags().StringSliceVar(&asked.without, "without", nil, "Leave out a platform no machine was there to test: macos, windows, android or web")
}

// because declares the flag that gives the reason.
func (asked *contents) because(command *cobra.Command) {
	command.Flags().StringVar(&asked.reason, "reason", "", "Why the platforms of --without are left out, for the version's notes")
}

// members are platforms as a delivery selects them.
func members(platforms []catalog.Platform) []cijobs.Member {
	var selected []cijobs.Member
	for _, platform := range platforms {
		selected = append(selected, cijobs.Member{Name: platform.Name, Title: platform.Title, Release: platform.Package, Target: platform.Target})
	}
	return selected
}

// undelivered decides what is left to deliver at the newest of revisions
// that qualified what is asked for.
func (asked *contents) undelivered(ctx context.Context, trustedRoot string, revisions []string) (*cijobs.Undelivered, storeRecords, error) {
	carried, left, err := catalog.Without(asked.without)
	if err != nil {
		return nil, storeRecords{}, err
	}
	// The newest public version is read before the qualifications: one
	// published meanwhile leaves its packages due, and the publisher finds
	// their tree public.
	records, err := openRecords(ctx, trustedRoot)
	if err != nil {
		return nil, storeRecords{}, err
	}
	latest, err := records.latest()
	if err != nil {
		return nil, storeRecords{}, err
	}
	next, err := cijobs.NextDelivery(records, revisions, members(carried), members(left), latest, catalog.Hosts)
	return next, records, err
}

// undeliveredCommand decides what a delivery has to do.
func undeliveredCommand() *cobra.Command {
	var trustedRoot string
	var within int
	var githubOutput bool
	var asked contents
	command := &cobra.Command{
		Use:   "undelivered",
		Short: "Find the newest qualified revision and what is left to deliver of it",
		Long: "Walk the checkout's history back from its commit, along the first parent, to " +
			"the newest revision at which protected main qualified the package of every " +
			"platform the SDK supports. Read from the product store, verifying each " +
			"proof, whether the newest public version is recorded to expose those " +
			"packages, and print them with the roles that must run them before a version " +
			"does. A newer revision that lacks some platforms is printed as waiting, with " +
			"how each stands. An older revision is never delivered once a newer one " +
			"qualified.\n\n" +
			"With --without, a version leaves that platform out, and the revision is the " +
			"newest that qualified the others. That is for a platform no machine was " +
			"there to test. One that qualified there belongs in the version, and one " +
			"whose checks failed stops the delivery. Linux is in every version. Nothing " +
			"is planned or built.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			revisions, err := firstParents(cmd.Context(), os.Getenv("NUCLEUS_WORKSPACE_ROOT"), within)
			if err != nil {
				return err
			}
			next, _, err := asked.undelivered(cmd.Context(), trustedRoot, revisions)
			if err != nil {
				return err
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
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.IntVar(&within, "within", 50, "How many revisions to look back through")
	flags.BoolVar(&githubOutput, "github-output", false, "Also write this step's outputs: the revision, whether a version is due, and the candidates' roles as a matrix")
	asked.leavingOut(command)
	return command
}

// undeliveredOutputs are what a workflow reads: the revision, whether a
// version of it is due, and the candidates as a matrix, empty as [].
func undeliveredOutputs(next *cijobs.Undelivered) (map[string]string, error) {
	candidates, err := json.Marshal(next.Candidates)
	if err != nil {
		return nil, err
	}
	due := next.Revision != "" && next.Version == nil
	return map[string]string{"revision": next.Revision, "candidates": string(candidates), "due": strconv.FormatBool(due)}, nil
}

// assembleCommand joins the qualified packages of the checked-out revision.
func assembleCommand() *cobra.Command {
	var trustedRoot string
	var githubOutput bool
	var asked contents
	command := &cobra.Command{
		Use:   "assemble FILE",
		Short: "Join the packages the checked-out revision qualified into one release",
		Long: "Require protected main to have qualified the package of every platform at " +
			"the checked-out commit, take those packages from the product store, render " +
			"their documentation, join them into one release and write its archive to " +
			"FILE. Each package must be the one its qualification names. Print the " +
			"archive's digest with the packages it holds.\n\n" +
			"--without leaves a platform out as it does for collider ci undelivered, and " +
			"needs a --reason, which the version's notes tell. SwiftPM on that platform " +
			"then names the newest version that carries it. This runs the pinned " +
			"toolchain of the Linux role and builds nothing of a platform.",
		Args: cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			ctx := cmd.Context()
			if host, err := role.Host(); err != nil {
				return err
			} else if host != role.Linux {
				return fmt.Errorf("a release is assembled on the %s role", role.Linux)
			}
			workspace := os.Getenv("NUCLEUS_WORKSPACE_ROOT")
			revisions, err := firstParents(ctx, workspace, 1)
			if err != nil {
				return err
			}
			carried, left, err := catalog.Without(asked.without)
			if err != nil {
				return err
			}
			omissions, err := cijobs.Omissions(members(left), asked.reason)
			if err != nil {
				return err
			}
			next, records, err := asked.undelivered(ctx, trustedRoot, revisions)
			if err != nil {
				return err
			}
			if next.Revision == "" {
				return unqualified(revisions[0], next)
			}
			if len(omissions) > 0 {
				scratch, err := os.MkdirTemp("", "sdk-history-")
				if err != nil {
					return err
				}
				defer os.RemoveAll(scratch)
				past, err := publicHistory(ctx, scratch, cmd.ErrOrStderr())
				if err != nil {
					return err
				}
				if err := past.tell(ctx, omissions); err != nil {
					return err
				}
			}
			digest, err := assemble(ctx, cmd.ErrOrStderr(), records, carried, omissions, next.Packages, args[0])
			if err != nil {
				return err
			}
			if err := printJSON(cmd, struct {
				Revision string             `json:"revision"`
				Release  string             `json:"release"`
				Packages []cijobs.Package   `json:"packages"`
				Without  []release.Omission `json:"without,omitempty"`
			}{next.Revision, digest, next.Packages, omissions}); err != nil || !githubOutput {
				return err
			}
			return stepOutputs(map[string]string{"release": digest})
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&githubOutput, "github-output", false, "Also write this step's output: the digest of the release")
	asked.leavingOut(command)
	asked.because(command)
	return command
}

// unqualified says what keeps a revision from being released.
func unqualified(revision string, next *cijobs.Undelivered) error {
	if next.Waiting == nil {
		return fmt.Errorf("no platform of the SDK qualified at %s", revision)
	}
	var lacks []string
	for _, platform := range catalog.Platforms {
		if standing, lacking := next.Waiting.Lacks[platform.Title]; lacking {
			lacks = append(lacks, platform.Title+" is "+standing)
		}
	}
	return fmt.Errorf("the SDK is not qualified at %s: %s", revision, strings.Join(lacks, ", "))
}

// assemble writes the release of the carried platforms to destination and
// returns its digest. The plan takes each package from the store under the
// key this checkout derives. That must be the package the qualification
// names, so nothing else can reach a version.
func assemble(ctx context.Context, log io.Writer, records storeRecords, carried []catalog.Platform, omissions []release.Omission, packages []cijobs.Package, destination string) (string, error) {
	options := plan.Options{
		Workspace: os.Getenv("NUCLEUS_WORKSPACE_ROOT"), Repository: records.repository, Verifier: records.verifier,
		Log: log, DeclaredKeys: true, Expect: map[string]string{},
	}
	for _, pkg := range packages {
		options.Expect[pkg.Release] = pkg.Key
	}
	tasks := append(catalog.Tasks(framework.Release), catalog.Assembly(carried, omissions)...)
	session, runErr := plan.Run(ctx, options, tasks, []string{catalog.SDKRelease})
	if session == nil {
		return "", runErr
	}
	defer session.Close()
	if runErr != nil {
		return "", runErr
	}
	for _, pkg := range packages {
		stored, found := session.Stored(pkg.Release)
		if !found || stored.Outputs["release"].Digest.String() != pkg.Digest {
			return "", fmt.Errorf("the store does not hold %s as its qualification names it", pkg.Release)
		}
	}
	file, err := session.Fetch(ctx, catalog.SDKRelease, "release")
	if err != nil {
		return "", err
	}
	if err := copyFile(file, destination); err != nil {
		return "", err
	}
	digest, err := sdk.SHA256File(destination)
	return "sha256:" + digest, err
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

// openRecords opens protected main's records in the product store.
func openRecords(ctx context.Context, trustedRoot string) (storeRecords, error) {
	repository, err := productRepository(productStore)
	if err != nil {
		return storeRecords{}, err
	}
	verifier, err := product.NewVerifier(trustedRoot)
	return storeRecords{ctx: ctx, verifier: verifier, repository: repository}, err
}
