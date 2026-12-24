package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/handed"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/release"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/runstore"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/task"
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
		selected = append(selected, cijobs.Member{Name: platform.Name, Title: platform.Title, Release: platform.Package})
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
	next, err := cijobs.NextDelivery(records, revisions, members(carried), members(left), latest)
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
			"packages, and print them. " +
			"A newer revision that lacks some platforms is printed as waiting, with " +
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
			due := next.Revision != "" && next.Version == nil
			if due && next.Waiting != nil && next.Waiting.Candidate != "" {
				return fmt.Errorf("qualify the newer candidate %s at %s before delivery", next.Waiting.Candidate, next.Waiting.Revision)
			}
			return stepOutputs(map[string]string{"revision": next.Revision, "due": strconv.FormatBool(due)})
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.IntVar(&within, "within", 50, "How many revisions to look back through")
	flags.BoolVar(&githubOutput, "github-output", false, "Also write this step's outputs: the revision, and whether a version is due")
	asked.leavingOut(command)
	return command
}

// assembleCommand joins the qualified packages of the checked-out revision.
func assembleCommand() *cobra.Command {
	var trustedRoot, verdict string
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
			"toolchain of the Linux role and builds nothing of a platform.\n\n" +
			"--rehearse joins the packages of whichever platforms qualified or passed in " +
			"what collider ci verdict printed of the commit, so that CI finds what would " +
			"stop a release on the push or pull request that caused it. A package that " +
			"attempt did not publish comes from its run's artifacts. What it writes is " +
			"for no numbered version. Without Linux's package it joins nothing, writes " +
			"no file and succeeds.",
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
			if verdict != "" {
				release, err := rehearsal(ctx, cmd, trustedRoot, revisions[0], verdict, args[0])
				if err != nil || !githubOutput {
					return err
				}
				return stepOutputs(map[string]string{"release": release})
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
			if err := tellHistory(ctx, cmd.ErrOrStderr(), omissions); err != nil {
				return err
			}
			digest, err := assemble(ctx, cmd.ErrOrStderr(), records, nil, carried, omissions, next.Packages, args[0])
			if err != nil {
				return err
			}
			if err := printJSON(cmd, joined{next.Revision, digest, next.Packages, omissions}); err != nil || !githubOutput {
				return err
			}
			return stepOutputs(map[string]string{"release": digest})
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&githubOutput, "github-output", false, "Also write this step's output: the digest of the release")
	flags.StringVar(&verdict, "rehearse", "", "Join whichever platforms the verdict in this file qualified or passed, for no numbered version")
	asked.leavingOut(command)
	asked.because(command)
	command.MarkFlagsMutuallyExclusive("rehearse", "without")
	command.MarkFlagsMutuallyExclusive("rehearse", "reason")
	return command
}

// joined is what an assembly prints: the release and what it was made of.
type joined struct {
	Revision string             `json:"revision"`
	Release  string             `json:"release"`
	Packages []cijobs.Package   `json:"packages"`
	Without  []release.Omission `json:"without,omitempty"`
}

// rehearsal joins what the verdict in the file at path lets a join of
// revision hold, as assemble does for a version, and returns the digest of
// what it wrote to destination. It returns none without Linux, which every
// version carries.
func rehearsal(ctx context.Context, cmd *cobra.Command, trustedRoot, revision, path, destination string) (string, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	var decided judged
	if err := json.Unmarshal(data, &decided); err != nil {
		return "", fmt.Errorf("read the verdict in %s: %w", path, err)
	}
	if decided.Revision != revision {
		return "", fmt.Errorf("the verdict is on %s, and the checkout is %s", decided.Revision, revision)
	}
	selected, err := cijobs.Rehearse(decided.Verdicts, members(catalog.Platforms))
	if err != nil {
		return "", err
	}
	var names []string
	for _, member := range selected.Lacking {
		names = append(names, member.Name)
	}
	if slices.Contains(names, "linux") {
		fmt.Fprintf(cmd.ErrOrStderr(), "Linux did not pass at %s, so there is nothing to join\n", revision)
		return "", nil
	}
	carried, _, err := catalog.Without(names)
	if err != nil {
		return "", err
	}
	if err := tellHistory(ctx, cmd.ErrOrStderr(), selected.Without); err != nil {
		return "", err
	}
	records, err := openRecords(ctx, trustedRoot)
	if err != nil {
		return "", err
	}
	var run *runstore.Store
	if selected.Unpublished {
		if run, err = runstore.FromJob(secrets.runtime); err != nil {
			return "", err
		}
	}
	digest, err := assemble(ctx, cmd.ErrOrStderr(), records, run, carried, selected.Without, selected.Packages, destination)
	if err != nil {
		return "", err
	}
	if enabled, _ := cmd.Flags().GetBool("github-output"); enabled {
		if err := discovery(destination, digest, decided); err != nil {
			return "", err
		}
	}
	return digest, printJSON(cmd, joined{revision, digest, selected.Packages, selected.Without})
}

// tellHistory completes each omission with the newest public version that
// carries its platform.
func tellHistory(ctx context.Context, log io.Writer, omissions []release.Omission) error {
	if len(omissions) == 0 {
		return nil
	}
	scratch, err := os.MkdirTemp("", "sdk-history-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(scratch)
	past, err := publicHistory(ctx, scratch, log)
	if err != nil {
		return err
	}
	return past.tell(ctx, omissions)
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
// names, so nothing else can reach a version. With run, an attempt published
// nothing: each package is taken as its verdict names it, from the store
// when an earlier run built it and otherwise from the run.
func assemble(ctx context.Context, log io.Writer, records storeRecords, run *runstore.Store, carried []catalog.Platform, omissions []release.Omission, packages []cijobs.Package, destination string) (string, error) {
	options := plan.Options{
		Workspace: os.Getenv("NUCLEUS_WORKSPACE_ROOT"), Repository: records.repository, Verifier: records.verifier,
		Log: log, DeclaredKeys: true, Expect: map[string]string{},
	}
	tasks := catalog.Tasks(framework.Release)
	for _, pkg := range packages {
		if run == nil {
			options.Expect[pkg.Release] = pkg.Key
			continue
		}
		at := slices.IndexFunc(tasks, func(t task.Task) bool { return t.Name == pkg.Release })
		if at < 0 {
			return "", fmt.Errorf("the catalog declares no %s", pkg.Release)
		}
		tasks[at] = handed.Product(tasks[at], "release", pkg.Digest, func(ctx context.Context, path string) error {
			return records.take(ctx, run, pkg.Key, path)
		})
	}
	tasks = append(tasks, catalog.Assembly(carried, omissions)...)
	session, runErr := plan.Run(ctx, options, tasks, []string{catalog.SDKRelease})
	if session == nil {
		return "", runErr
	}
	defer session.Close()
	if runErr != nil {
		return "", runErr
	}
	for _, pkg := range packages {
		if run != nil {
			// The stand-in compared the digest.
			break
		}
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

// take writes the release output of the product under key to path: the
// store's when protected main published it, and otherwise the one a job of
// this run shared.
func (records storeRecords) take(ctx context.Context, run *runstore.Store, key, path string) error {
	stored, err := records.verifier.Lookup(ctx, records.repository, key)
	if err == nil {
		return product.MaterializeCached(ctx, records.repository, stored.Outputs["release"], path)
	}
	if !errors.Is(err, product.ErrMissing) && !errors.Is(err, product.ErrUnproven) {
		return err
	}
	scratch, err := os.MkdirTemp(filepath.Dir(path), "handed-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(scratch)
	packed := filepath.Join(scratch, "packed.tar")
	if found, err := run.Get(ctx, "product-"+key, packed); err != nil {
		return err
	} else if !found {
		return fmt.Errorf("neither the store nor this run holds product %s", key)
	}
	handoff := product.NewHandoff(filepath.Join(scratch, "handoff"))
	if err := handoff.Add(key, packed); err != nil {
		return err
	}
	shared, _ := handoff.Result(key)
	return handoff.Materialize(ctx, shared.Outputs["release"], path)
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
