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

	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cijobs"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/handed"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/runstore"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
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
			revisions, err := firstParents(cmd.Context(), os.Getenv("BITMEADOW_WORKSPACE_ROOT"), within)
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
	var trustedRoot string
	var githubOutput bool
	var asked contents
	var rehearsing rehearsal
	command := &cobra.Command{
		Use:   "assemble FILE",
		Short: "Join the packages the checked-out revision qualified into one release",
		Long: "Require protected main to have qualified the package of every platform at " +
			"the checked-out commit, take those packages from the product store, render " +
			"their documentation, join them into one release, resolve it with SwiftPM as " +
			"an application does and write its archive to FILE. Each package must be the " +
			"one its qualification names. A join of the same packages that the store " +
			"holds is taken from there. Print the archive's digest with the packages it " +
			"holds.\n\n" +
			"--without leaves a platform out as it does for collider ci undelivered, and " +
			"needs a --reason, which the version's notes tell. SwiftPM on that platform " +
			"then names the newest version that carries it. This runs the pinned " +
			"toolchain of the Linux role and builds nothing of a platform.\n\n" +
			"--rehearse joins the packages of whichever platforms qualified or passed in " +
			"what collider ci verdict printed of the commit, so that CI finds what would " +
			"stop a release on the push or pull request that caused it. A package that " +
			"attempt did not publish comes from its run's artifacts. What it writes is " +
			"for no numbered version. Without Linux's package it joins nothing, writes " +
			"no file and succeeds. --publish and --index go with it.",
		Args: cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			ctx := cmd.Context()
			if host, err := role.Host(); err != nil {
				return err
			} else if host != role.Linux {
				return fmt.Errorf("a release is assembled on the %s role", role.Linux)
			}
			workspace := os.Getenv("BITMEADOW_WORKSPACE_ROOT")
			revisions, err := firstParents(ctx, workspace, 1)
			if err != nil {
				return err
			}
			if rehearsing.verdict != "" {
				if rehearsing.publish {
					if err := testingPush.require(); err != nil {
						return err
					}
				}
				release, err := rehearsing.join(ctx, cmd, trustedRoot, revisions[0], args[0])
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
			release, err := assemble(ctx, cmd.ErrOrStderr(), records, assembly{carried: carried, omissions: omissions, packages: next.Packages}, args[0])
			if err != nil {
				return err
			}
			if err := printJSON(cmd, joined{next.Revision, release.digest, next.Packages, omissions}); err != nil || !githubOutput {
				return err
			}
			return stepOutputs(map[string]string{"release": release.digest})
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&githubOutput, "github-output", false, "Also write this step's output: the digest of the release")
	flags.StringVar(&rehearsing.verdict, "rehearse", "", "Join whichever platforms the verdict in this file qualified or passed, for no numbered version")
	flags.StringVar(&rehearsing.index, "index", "", "Write to this file the index the Bitmeadow CLI finds the rehearsed packages by")
	flags.BoolVar(&rehearsing.publish, "publish", false, "Keep the rehearsed release and its check in the product store, on a protected push")
	asked.leavingOut(command)
	asked.because(command)
	command.MarkFlagsMutuallyExclusive("rehearse", "without")
	command.MarkFlagsMutuallyExclusive("rehearse", "reason")
	return command
}

// joined is what an assembly prints: the release and what it was made of.
type joined struct {
	Revision string               `json:"revision"`
	Release  string               `json:"release"`
	Packages []cijobs.Package     `json:"packages"`
	Without  []sdkformat.Omission `json:"without,omitempty"`
}

// rehearsed reads what the verdict in the file at path lets a join of
// revision hold.
func rehearsed(path, revision string) (judged, cijobs.Rehearsal, error) {
	var decided judged
	data, err := os.ReadFile(path)
	if err != nil {
		return decided, cijobs.Rehearsal{}, err
	}
	if err := json.Unmarshal(data, &decided); err != nil {
		return decided, cijobs.Rehearsal{}, fmt.Errorf("read the verdict in %s: %w", path, err)
	}
	if decided.Revision != revision {
		return decided, cijobs.Rehearsal{}, fmt.Errorf("the verdict is on %s, and the checkout is %s", decided.Revision, revision)
	}
	selected, err := cijobs.Rehearse(decided.Verdicts, members(catalog.Platforms))
	return decided, selected, err
}

// A rehearsal is a join of what a run's verdict passed.
type rehearsal struct {
	// verdict is the file that holds what collider ci verdict printed.
	verdict string
	// index is where the packages are named for the Bitmeadow CLI, if
	// anywhere.
	index   string
	publish bool
}

// join joins what the verdict on revision allows, as assemble does for a
// version, and returns the digest of what it wrote to destination. It
// returns none without Linux, which every version carries.
func (asked rehearsal) join(ctx context.Context, cmd *cobra.Command, trustedRoot, revision, destination string) (string, error) {
	decided, selected, err := rehearsed(asked.verdict, revision)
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
	wanted := assembly{carried: carried, omissions: selected.Without, packages: selected.Packages, publish: asked.publish}
	if selected.Unpublished {
		if wanted.run, err = runstore.FromJob(secrets.runtime); err != nil {
			return "", err
		}
	}
	release, err := assemble(ctx, cmd.ErrOrStderr(), records, wanted, destination)
	if err != nil {
		return "", err
	}
	if asked.index != "" {
		if err := discovery(asked.index, release.digest, release.record, decided); err != nil {
			return "", err
		}
	}
	return release.digest, printJSON(cmd, joined{revision, release.digest, selected.Packages, selected.Without})
}

// tellHistory completes each omission with the newest public version that
// carries its platform.
func tellHistory(ctx context.Context, log io.Writer, omissions []sdkformat.Omission) error {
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

// An assembly is what a release is joined of.
type assembly struct {
	carried   []catalog.Platform
	omissions []sdkformat.Omission
	packages  []cijobs.Package
	// run holds the packages of an attempt that published nothing. Each is
	// then taken as its verdict names it, from the store when an earlier run
	// built it and otherwise from the run. It is nil when the store holds
	// them all.
	run *runstore.Store
	// publish keeps the documentation, the release and its check in the
	// product store, as protected main's.
	publish bool
}

// A resolved release is one SwiftPM resolved: its archive's digest and its
// record.
type resolved struct {
	digest string
	record sdkformat.Record
}

// joining plans the assembly over the checkout's catalog. The plan takes
// each package from the store under the key this checkout derives. That must
// be the package the qualification names, so nothing else can reach a
// version.
func (records storeRecords) joining(log io.Writer, wanted assembly) (plan.Options, []task.Task, error) {
	options := plan.Options{
		Workspace: os.Getenv("BITMEADOW_WORKSPACE_ROOT"), Repository: records.repository, Verifier: records.verifier,
		Log: log, DeclaredKeys: true, Expect: map[string]string{},
	}
	tasks := catalog.Tasks(framework.Release)
	for _, pkg := range wanted.packages {
		if wanted.run == nil {
			options.Expect[pkg.Release] = pkg.Key
			continue
		}
		at := slices.IndexFunc(tasks, func(t task.Task) bool { return t.Name == pkg.Release })
		if at < 0 {
			return plan.Options{}, nil, fmt.Errorf("the catalog declares no %s", pkg.Release)
		}
		tasks[at] = handed.Product(tasks[at], "release", pkg.Digest, func(ctx context.Context, path string) error {
			return records.take(ctx, wanted.run, pkg.Key, path)
		})
	}
	return options, append(tasks, catalog.Assembly(wanted.carried, wanted.omissions)...), nil
}

// holds requires that the packages a session read from the store are the
// ones wanted.
func (wanted assembly) holds(session *plan.Session) error {
	if wanted.run != nil {
		// The stand-in compared each digest.
		return nil
	}
	for _, pkg := range wanted.packages {
		stored, found := session.Stored(pkg.Release)
		if !found || stored.Outputs["release"].Digest.String() != pkg.Digest {
			return fmt.Errorf("the store does not hold %s as its qualification names it", pkg.Release)
		}
	}
	return nil
}

// assemble writes the wanted release to destination once SwiftPM has
// resolved it.
func assemble(ctx context.Context, log io.Writer, records storeRecords, wanted assembly, destination string) (resolved, error) {
	options, tasks, err := records.joining(log, wanted)
	if err != nil {
		return resolved{}, err
	}
	if wanted.publish {
		if wanted.run != nil {
			return resolved{}, fmt.Errorf("a join of packages the store lacks is not published")
		}
		if options.Repository, err = witnessRepository(productStore); err != nil {
			return resolved{}, err
		}
		if options.Signer, err = product.NewSigner(options.Verifier, secrets.identity); err != nil {
			return resolved{}, err
		}
		options.Publish = true
	}
	session, runErr := plan.Run(ctx, options, tasks, []string{catalog.SDKResolution})
	if session == nil {
		return resolved{}, runErr
	}
	defer session.Close()
	if err := errors.Join(runErr, wanted.holds(session)); err != nil {
		return resolved{}, err
	}
	record, err := session.Fetch(ctx, catalog.SDKResolution, "record")
	if err != nil {
		return resolved{}, err
	}
	var release resolved
	if release.record, err = readRecord(record); err != nil {
		return resolved{}, err
	}
	file, err := session.Fetch(ctx, catalog.SDKRelease, "release")
	if err != nil {
		return resolved{}, err
	}
	if err := copyFile(file, destination); err != nil {
		return resolved{}, err
	}
	digest, err := sdkformat.SHA256File(destination)
	release.digest = "sha256:" + digest
	return release, err
}

// readRecord reads the record SDKResolution keeps of a release.
func readRecord(path string) (sdkformat.Record, error) {
	var record sdkformat.Record
	data, err := os.ReadFile(path)
	if err != nil {
		return record, err
	}
	if err := json.Unmarshal(data, &record); err != nil {
		return record, fmt.Errorf("read the release's record: %w", err)
	}
	return record, nil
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
