package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os/exec"
	"regexp"
	"slices"
	"strings"

	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"github.com/spf13/cobra"
	"oras.land/oras-go/v2/registry/remote"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cijobs"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
)

var (
	commitName = regexp.MustCompile(`^[0-9a-f]{40}$`)
	digestName = regexp.MustCompile(`^sha256:[0-9a-f]{64}$`)
)

// storeRecords reads protected main's records about releases from the
// product store, verifying the proof of each.
type storeRecords struct {
	ctx        context.Context
	verifier   *product.Verifier
	repository *remote.Repository
}

// decoded reads a record's evidence into value, and reports the digest of
// the manifest that holds it. A record the store lacks decodes nothing.
func decoded[T any](what string, evidence []byte, descriptor oci.Descriptor, found bool, err error) (*T, string, error) {
	if err != nil || !found {
		return nil, "", err
	}
	value := new(T)
	if err := json.Unmarshal(evidence, value); err != nil {
		return nil, "", fmt.Errorf("read %s: %w", what, err)
	}
	return value, descriptor.Digest.String(), nil
}

func (s storeRecords) Qualified(release, revision string) (*cijobs.Qualification, string, error) {
	evidence, descriptor, found, err := s.verifier.Qualified(s.ctx, s.repository, release, revision)
	return decoded[cijobs.Qualification]("the qualification of "+release, evidence, descriptor, found, err)
}

// Standings reads how an attempt left each release from the inventory that
// closed it. An attempt that opened and never closed is recorded, and says
// nothing of any release.
func (s storeRecords) Standings(run int64, attempt int) (map[string]string, bool, error) {
	recorded := false
	for _, stage := range []string{product.Closed, product.Opened} {
		listing, _, _, found, err := s.verifier.Inventory(s.ctx, s.repository, product.Stage{Run: run, Attempt: attempt, Stage: stage})
		if err != nil {
			return nil, false, fmt.Errorf("read the %s inventory of %d/%d: %w", stage, run, attempt, err)
		}
		if !found {
			continue
		}
		recorded = true
		if stage == product.Closed {
			var inventory cijobs.Inventory
			if err := json.Unmarshal(listing, &inventory); err != nil {
				return nil, false, fmt.Errorf("read the %s inventory of %d/%d: %w", stage, run, attempt, err)
			}
			return inventory.Releases, true, nil
		}
	}
	return nil, recorded, nil
}

// promoted reads what a version is recorded to expose, and none for a
// version without a record.
func (s storeRecords) promoted(version string) (*cijobs.Publication, string, error) {
	evidence, descriptor, found, err := s.verifier.Promoted(s.ctx, s.repository, catalog.SDKRelease, version)
	return decoded[cijobs.Publication]("the promotion of "+version, evidence, descriptor, found, err)
}

// latest is what the newest public version is recorded to expose. A version
// whose delivery stopped before its record has none, so its packages are
// still to be delivered, and the publisher then finds its tree public.
func (s storeRecords) latest() (*cijobs.Publication, error) {
	versions, err := publicVersions(s.ctx)
	if err != nil || len(versions) == 0 {
		return nil, err
	}
	publication, _, err := s.promoted(versions[len(versions)-1].Version)
	return publication, err
}

// publicTags asks the public SDK repository what tags matching a pattern
// resolve to: for an annotated tag, the commit it names.
func publicTags(ctx context.Context, pattern string) (map[string]string, error) {
	remote := "https://github.com/" + sdkformat.Repository + ".git"
	// An annotated tag lists its object and, peeled, the commit it names.
	out, err := exec.CommandContext(ctx, "git", "ls-remote", "--tags", remote, "refs/tags/"+pattern, "refs/tags/"+pattern+"^{}").Output()
	if err != nil {
		return nil, fmt.Errorf("read the tags %s of %s: %w", pattern, remote, err)
	}
	commits := map[string]string{}
	for line := range strings.Lines(string(out)) {
		object, ref, ok := strings.Cut(strings.TrimSpace(line), "\t")
		if !ok || !commitName.MatchString(object) {
			continue
		}
		tag, peeled := strings.CutSuffix(strings.TrimPrefix(ref, "refs/tags/"), "^{}")
		if _, listed := commits[tag]; peeled || !listed {
			commits[tag] = object
		}
	}
	return commits, nil
}

// publicCommit asks the public SDK repository what a tag resolves to.
func publicCommit(ctx context.Context, tag string) (string, error) {
	commits, err := publicTags(ctx, tag)
	if err != nil {
		return "", err
	}
	commit, published := commits[tag]
	if !published {
		return "", fmt.Errorf("https://github.com/%s.git does not publish %s", sdkformat.Repository, tag)
	}
	return commit, nil
}

func printJSON(cmd *cobra.Command, value any) error {
	encoder := json.NewEncoder(cmd.OutOrStdout())
	encoder.SetIndent("", "  ")
	return encoder.Encode(value)
}

// publishedCommand records that a version exposes a qualified release.
func publishedCommand() *cobra.Command {
	var trustedRoot, archive string
	var record bool
	var asked contents
	command := &cobra.Command{
		Use:   "published REVISION VERSION COMMIT",
		Short: "Check a public SDK version and record its promotion",
		Long: "Read the qualification of each platform's package at REVISION and require " +
			"the public SDK repository to resolve VERSION to COMMIT. With --record, " +
			"protected main's delivery records the promotion in the product store: the " +
			"version and the commit, bound to the digest of the release, to each package " +
			"it carries with its qualification, and to the platforms it leaves out. The " +
			"record is named by the version, and the first one stands: one that names " +
			"another commit fails. It is the last record of a version: with it the " +
			"release is delivered.\n\n" +
			"--without and --reason are the ones the release was assembled with.",
		Args: cobra.ExactArgs(3),
		RunE: func(cmd *cobra.Command, args []string) error {
			revision, version, commit := args[0], args[1], args[2]
			if _, err := cijobs.ParseVersion(version); err != nil {
				return err
			}
			if !commitName.MatchString(commit) {
				return fmt.Errorf("invalid commit %q", commit)
			}
			if !commitName.MatchString(revision) {
				return fmt.Errorf("invalid revision %q", revision)
			}
			if !digestName.MatchString(archive) {
				return fmt.Errorf("invalid release digest %q", archive)
			}
			carried, left, err := catalog.Without(asked.without)
			if err != nil {
				return err
			}
			omissions, err := cijobs.Omissions(members(left), asked.reason)
			if err != nil {
				return err
			}
			attempt, err := attemptOfJob("a publication")
			if err != nil {
				return err
			}
			records, err := openRecords(cmd.Context(), trustedRoot)
			if err != nil {
				return err
			}
			// The version is public, so what it leaves out is no longer
			// judged: a machine may have tested it since.
			next, err := cijobs.NextDelivery(records, []string{revision}, members(carried), nil, nil)
			if err != nil {
				return err
			}
			if next.Revision == "" {
				return unqualified(revision, next)
			}
			public, err := publicCommit(cmd.Context(), version)
			if err != nil {
				return err
			}
			if public != commit {
				return fmt.Errorf("%s resolves to %s, not %s", version, public, commit)
			}
			publication := &cijobs.Publication{
				Release: catalog.SDKRelease, Package: archive, Packages: next.Packages, Without: omissions,
				Repository: sdkformat.Repository, Tag: version, Commit: commit,
				Revision: revision, Run: attempt.run, Attempt: attempt.attempt,
			}
			if record {
				if publication, err = recordPromotion(cmd.Context(), records, publication); err != nil {
					return err
				}
			}
			return printJSON(cmd, publication)
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.StringVar(&archive, "release", "", "The digest of the release collider ci assemble wrote")
	flags.BoolVar(&record, "record", false, "Record the promotion in the product store, signed with the job's identity and written with the registry credentials in COLLIDER_REGISTRY_USER and COLLIDER_REGISTRY_TOKEN")
	asked.leavingOut(command)
	asked.because(command)
	return command
}

// recordPromotion writes the promotion that names the version, and returns
// the one that stands. A version already promoted keeps its first record
// when that names the same commit: a release whose tree is the same shares
// the version.
func recordPromotion(ctx context.Context, records storeRecords, publication *cijobs.Publication) (*cijobs.Publication, error) {
	version := publication.Tag
	promoted, _, err := records.promoted(version)
	if err != nil {
		return nil, err
	}
	if promoted != nil {
		if promoted.Commit != publication.Commit {
			return nil, fmt.Errorf("%s is recorded as promoted at %s, and a version never moves", version, promoted.Commit)
		}
		return promoted, nil
	}
	recorder, err := newRecorder(records.verifier, product.NewDeliverySigner)
	if err != nil {
		return nil, err
	}
	data, err := json.Marshal(publication)
	if err != nil {
		return nil, err
	}
	if _, err := product.MarkPromoted(ctx, recorder.repository, catalog.SDKRelease, version, data, recorder.sign(ctx)); err != nil {
		return nil, fmt.Errorf("record the promotion of %s: %w", version, err)
	}
	return publication, nil
}

// A publicVersion is one version of the public repository and what the
// protected store records behind it.
type publicVersion struct {
	Version string `json:"version"`
	Commit  string `json:"commit"`
	// Promotion is the digest of the record that the version is a release.
	// A version published before promotions were recorded has none, and
	// stays listed so.
	Promotion   string              `json:"promotion,omitempty"`
	Publication *cijobs.Publication `json:"publication,omitempty"`
}

// publicVersions lists the versions the public SDK repository tags, oldest
// first, each with the commit it names.
func publicVersions(ctx context.Context) ([]publicVersion, error) {
	commits, err := publicTags(ctx, "0.*")
	if err != nil {
		return nil, err
	}
	var numbered []cijobs.Version
	for tag := range commits {
		if version, err := cijobs.ParseVersion(tag); err == nil {
			numbered = append(numbered, version)
		}
	}
	slices.SortFunc(numbered, cijobs.Version.Compare)
	var versions []publicVersion
	for _, version := range numbered {
		versions = append(versions, publicVersion{Version: version.String(), Commit: commits[version.String()]})
	}
	return versions, nil
}

// versionsCommand reconciles the public versions with the store's records.
func versionsCommand() *cobra.Command {
	var trustedRoot string
	command := &cobra.Command{
		Use:   "versions",
		Short: "List the public SDK versions and the promotion recorded behind each",
		Long: "List every version the public SDK repository publishes, oldest first, " +
			"with the commit it names, and read from the product store, verifying each " +
			"proof, the promotion recorded for it: each platform's package it exposes " +
			"with its qualification, the platforms it leaves out, and the revision it " +
			"was published from. A version published " +
			"before promotions were recorded is listed without one, so what the store " +
			"cannot account for stays visible. Fail when a promotion names another " +
			"commit than the public version: a version never moves.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, args []string) error {
			records, err := openRecords(cmd.Context(), trustedRoot)
			if err != nil {
				return err
			}
			versions, err := publicVersions(cmd.Context())
			if err != nil {
				return err
			}
			var moved []string
			for index := range versions {
				version := &versions[index]
				if version.Publication, version.Promotion, err = records.promoted(version.Version); err != nil {
					return err
				}
				if version.Publication != nil && version.Publication.Commit != version.Commit {
					moved = append(moved, fmt.Sprintf("%s is public at %s and promoted at %s", version.Version, version.Commit, version.Publication.Commit))
				}
			}
			if err := printJSON(cmd, versions); err != nil {
				return err
			}
			if len(moved) > 0 {
				return fmt.Errorf("a version never moves: %s", strings.Join(moved, "; "))
			}
			return nil
		},
	}
	command.Flags().StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	return command
}
