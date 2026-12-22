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
	"oras.land/oras-go/v2"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/webapp"
)

var commitName = regexp.MustCompile(`^[0-9a-f]{40}$`)

// storeRecords reads protected main's records about releases from the
// product store, verifying the proof of each.
type storeRecords struct {
	ctx        context.Context
	verifier   *product.Verifier
	repository oras.ReadOnlyTarget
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

func (s storeRecords) Published(release, pkg string) (*cijobs.Publication, string, error) {
	evidence, descriptor, found, err := s.verifier.Published(s.ctx, s.repository, release, pkg)
	return decoded[cijobs.Publication]("the publication of "+release, evidence, descriptor, found, err)
}

func sdkRelease(combined bool) string {
	if combined {
		return webapp.Release
	}
	return catalog.SDKRelease
}

// delivered reads the SDK's delivery at a revision from the protected
// store: the release's qualification and the publication of the package the
// qualification names.
func delivered(ctx context.Context, trustedRoot, revision string, combined bool) (*cijobs.Delivery, storeRecords, error) {
	if !commitName.MatchString(revision) {
		return nil, storeRecords{}, fmt.Errorf("invalid revision %q", revision)
	}
	repository, err := productRepository(productStore)
	if err != nil {
		return nil, storeRecords{}, err
	}
	verifier, err := product.NewVerifier(trustedRoot)
	if err != nil {
		return nil, storeRecords{}, err
	}
	records := storeRecords{ctx: ctx, verifier: verifier, repository: repository}
	delivery, err := cijobs.Delivered(records, sdkRelease(combined), revision)
	return delivery, records, err
}

// publicTags asks the public SDK repository what tags matching a pattern
// resolve to: for an annotated tag, the commit it names.
func publicTags(ctx context.Context, pattern string) (map[string]string, error) {
	remote := "https://github.com/" + sdk.Repository + ".git"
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
		return "", fmt.Errorf("https://github.com/%s.git does not publish %s", sdk.Repository, tag)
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
	var trustedRoot string
	var record, combined bool
	command := &cobra.Command{
		Use:   "published REVISION VERSION COMMIT",
		Short: "Check a public SDK version and record its publication",
		Long: "Read the selected SDK qualification at REVISION and require the public " +
			"SDK repository to resolve VERSION to COMMIT. With --record, protected main's " +
			"delivery records the publication in the product store: the version and the " +
			"commit, bound to the package digest and the qualification. The record is " +
			"named by the package, and the first one stands: a later revision that " +
			"assembles the same bytes finds it, and one that names another commit " +
			"fails. It is also recorded under the version's own name, so the store can " +
			"be asked what stands behind any public version. The publication is the " +
			"last record of a version: with it the release is delivered.",
		Args: cobra.ExactArgs(3),
		RunE: func(cmd *cobra.Command, args []string) error {
			revision, version, commit := args[0], args[1], args[2]
			if _, err := cijobs.ParseVersion(version); err != nil {
				return err
			}
			if !commitName.MatchString(commit) {
				return fmt.Errorf("invalid commit %q", commit)
			}
			attempt, err := attemptOfJob("a publication")
			if err != nil {
				return err
			}
			delivery, records, err := delivered(cmd.Context(), trustedRoot, revision, combined)
			if err != nil {
				return err
			}
			public, err := publicCommit(cmd.Context(), version)
			if err != nil {
				return err
			}
			if public != commit {
				return fmt.Errorf("%s resolves to %s, not %s", version, public, commit)
			}
			publication := delivery.Publication
			if publication != nil && (publication.Commit != commit || publication.Tag != version) {
				return fmt.Errorf("%s is recorded as published as %s at %s, and a published version never moves", delivery.Package, publication.Tag, publication.Commit)
			}
			if publication == nil {
				publication = &cijobs.Publication{
					Release: delivery.Release, Package: delivery.Package, Repository: sdk.Repository, Tag: version, Commit: commit,
					Revision: revision, Run: attempt.run, Attempt: attempt.attempt, Qualification: delivery.Qualification,
				}
			}
			if record {
				if err := recordPublication(cmd.Context(), records, publication, delivery.Publication == nil); err != nil {
					return err
				}
				if delivery, _, err = delivered(cmd.Context(), trustedRoot, revision, combined); err != nil {
					return err
				}
			}
			return printJSON(cmd, delivery)
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&combined, "combined", false, "Use the combined desktop, Android and Web SDK qualification and publication")
	flags.BoolVar(&record, "record", false, "Record the publication in the product store, signed with the job's identity and written with the registry credentials in COLLIDER_REGISTRY_USER and COLLIDER_REGISTRY_TOKEN")
	return command
}

// recordPublication writes the promotion that names the version, and then a
// publication the store lacks. The publication completes the delivery, so it
// is written last: a job that stops between the two leaves the release
// undelivered, and the next delivery adds what is missing. A version already
// promoted stands when it names the same commit: another release whose
// package is the same tree shares the version and leaves its first promotion
// in place.
func recordPublication(ctx context.Context, records storeRecords, publication *cijobs.Publication, unrecorded bool) error {
	recorder, err := newRecorder(records.verifier, product.NewDeliverySigner)
	if err != nil {
		return err
	}
	data, err := json.Marshal(publication)
	if err != nil {
		return err
	}
	version := publication.Tag
	// Both packages share one public tag namespace. The evidence identifies
	// the selected release and its own qualification.
	evidence, descriptor, found, err := records.verifier.Promoted(ctx, records.repository, catalog.SDKRelease, version)
	promoted, _, err := decoded[cijobs.Publication]("the promotion of "+version, evidence, descriptor, found, err)
	if err != nil {
		return err
	}
	if promoted != nil && promoted.Commit != publication.Commit {
		return fmt.Errorf("%s is recorded as promoted at %s, and a version never moves", version, promoted.Commit)
	}
	if promoted == nil {
		if _, err := product.MarkPromoted(ctx, recorder.repository, catalog.SDKRelease, version, data, recorder.sign(ctx)); err != nil {
			return fmt.Errorf("record the promotion of %s: %w", version, err)
		}
	}
	if unrecorded {
		if _, err := product.MarkPublished(ctx, recorder.repository, publication.Release, publication.Package, data, recorder.sign(ctx)); err != nil {
			return fmt.Errorf("record the publication of %s: %w", publication.Release, err)
		}
	}
	return nil
}

// publicationCommand reads what the store holds for the SDK at a revision.
func publicationCommand() *cobra.Command {
	var combined bool
	var trustedRoot string
	command := &cobra.Command{
		Use:   "publication REVISION",
		Short: "Print the SDK release's qualification and publication at a revision",
		Long: "Read from the product store, verifying each proof, the qualification of " +
			"the selected SDK at a revision and the publication of the package the " +
			"qualification names, with the version that exposes it and the commit an " +
			"application pins. Print them, and fail when no version of the package is " +
			"recorded.",
		Args: cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			delivery, _, err := delivered(cmd.Context(), trustedRoot, args[0], combined)
			if err != nil {
				return err
			}
			if err := printJSON(cmd, delivery); err != nil {
				return err
			}
			if delivery.Publication == nil {
				return fmt.Errorf("the package %s of %s has no record of its publication", delivery.Package, args[0])
			}
			return nil
		},
	}
	command.Flags().BoolVar(&combined, "combined", false, "Use the combined desktop, Android and Web SDK qualification and publication")
	command.Flags().StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	return command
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
			"proof, the promotion recorded for it: the release it exposes, and the " +
			"revision and qualification it was published under. A version published " +
			"before promotions were recorded is listed without one, so what the store " +
			"cannot account for stays visible. Fail when a promotion names another " +
			"commit than the public version: a version never moves.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, args []string) error {
			repository, err := productRepository(productStore)
			if err != nil {
				return err
			}
			verifier, err := product.NewVerifier(trustedRoot)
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
				evidence, descriptor, found, err := verifier.Promoted(cmd.Context(), repository, catalog.SDKRelease, version.Version)
				if version.Publication, version.Promotion, err = decoded[cijobs.Publication]("the promotion of "+version.Version, evidence, descriptor, found, err); err != nil {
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
