package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os/exec"
	"regexp"
	"slices"
	"strconv"
	"strings"

	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"github.com/spf13/cobra"
	"oras.land/oras-go/v2"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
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

func (s storeRecords) Consumed(release, pkg, role string) (*cijobs.Consumption, string, error) {
	evidence, descriptor, found, err := s.verifier.Consumed(s.ctx, s.repository, release, pkg, role)
	return decoded[cijobs.Consumption]("the consumption of "+release+" on "+role, evidence, descriptor, found, err)
}

// delivered reads a release's delivery at a revision from the protected
// store: its qualification and the publication of the package the
// qualification names, with the consumption of a platform's package, and
// for a version the same for each platform package it joins.
func delivered(ctx context.Context, trustedRoot, release, revision string) (*cijobs.Delivery, storeRecords, error) {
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
	delivery, err := cijobs.Delivered(records, release, revision, catalog.Releases, catalog.Hosts)
	return delivery, records, err
}

// publicTag is the reference that exposes a delivery's package: the version
// for the release that joins every platform, and for a platform's package
// the tag its digest names.
func publicTag(delivery *cijobs.Delivery, version string) (string, error) {
	if delivery.Release == catalog.VersionedRelease {
		if !cijobs.IsVersion(version) {
			return "", fmt.Errorf("%s is published as a version 0.N.0, and --version is %q", delivery.Release, version)
		}
		return version, nil
	}
	if version != "" {
		return "", fmt.Errorf("%s is a platform's package, which no version names", delivery.Release)
	}
	if len(delivery.Targets) != 1 {
		return "", fmt.Errorf("%s is for %v: a platform package is for one target", delivery.Release, delivery.Targets)
	}
	return cijobs.PlatformTag(delivery.Targets[0], delivery.Package)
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

// publishedCommand records that a qualified release's package is public.
func publishedCommand() *cobra.Command {
	var trustedRoot, version string
	var record bool
	command := &cobra.Command{
		Use:   "published RELEASE COMMIT",
		Short: "Check a release's public reference and record its publication",
		Long: "Read the qualification of a release at this job's revision, derive the " +
			"public reference that exposes its package, and require the public SDK " +
			"repository to resolve that reference to COMMIT. A platform's package is " +
			"exposed as platform/TARGET/DIGEST. The release for every platform is " +
			"exposed as the version --version names, and only once each platform " +
			"package it joins is qualified at this revision as the bytes it joins, is " +
			"public and has run in an external application on its own role. With " +
			"--record, protected main records the publication in the product store: " +
			"the reference and the commit, bound to the package digest, the " +
			"qualification and, for a version, the platform packages it joins. The " +
			"record is named by the release and the package, and the first one stands: " +
			"a later revision that assembles the same bytes finds it, and one that " +
			"names another commit fails. A version is also recorded under its own " +
			"name, so the store can be asked what stands behind any public version. " +
			"The publication is the last record of a version, which has no consumer " +
			"of its own: with it the release is complete.",
		Args: cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			release, commit := args[0], args[1]
			if !commitName.MatchString(commit) {
				return fmt.Errorf("invalid commit %q", commit)
			}
			attempt, err := attemptOfJob("a publication")
			if err != nil {
				return err
			}
			delivery, records, err := delivered(cmd.Context(), trustedRoot, release, attempt.revision)
			if err != nil {
				return err
			}
			tag, err := publicTag(delivery, version)
			if err != nil {
				return err
			}
			if !delivery.Ready {
				return fmt.Errorf("%s joins packages that are not delivered at %s: %s", release, attempt.revision, strings.Join(delivery.Missing, "; "))
			}
			public, err := publicCommit(cmd.Context(), tag)
			if err != nil {
				return err
			}
			if public != commit {
				return fmt.Errorf("%s resolves to %s, not %s", tag, public, commit)
			}
			publication := delivery.Publication
			if publication != nil && (publication.Commit != commit || publication.Tag != tag) {
				return fmt.Errorf("%s is recorded as published as %s at %s, and a published reference never moves", delivery.Package, publication.Tag, publication.Commit)
			}
			if publication == nil {
				publication = &cijobs.Publication{
					Release: release, Package: delivery.Package, Repository: sdk.Repository, Tag: tag, Commit: commit,
					Revision: attempt.revision, Run: attempt.run, Attempt: attempt.attempt, Qualification: delivery.Qualification,
				}
				if version == "" {
					publication.Target = delivery.Targets[0]
				} else if publication.Packages, err = delivery.Joined(); err != nil {
					return err
				}
			}
			if record {
				if err := recordPublication(cmd.Context(), records, publication, delivery.Publication == nil, version); err != nil {
					return err
				}
				if delivery, _, err = delivered(cmd.Context(), trustedRoot, release, attempt.revision); err != nil {
					return err
				}
			}
			return printJSON(cmd, delivery)
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.StringVar(&version, "version", "", "The version 0.N.0 that exposes the release for every platform")
	flags.BoolVar(&record, "record", false, "Record the publication in the product store, signed with the job's identity and written with the registry credentials in COLLIDER_REGISTRY_USER and COLLIDER_REGISTRY_TOKEN")
	return command
}

// recordPublication writes for a version the promotion that names it, and
// then a publication the store lacks. The publication completes a version's
// delivery, so it is written last: a job that stops between the two leaves
// the release incomplete, and the next attempt adds what is missing. A
// version already promoted stands when it names the same commit: another
// release whose package is the same tree shares the version and leaves its
// first promotion in place.
func recordPublication(ctx context.Context, records storeRecords, publication *cijobs.Publication, unrecorded bool, version string) error {
	recorder, err := newRecorder(records.verifier, false)
	if err != nil {
		return err
	}
	data, err := json.Marshal(publication)
	if err != nil {
		return err
	}
	if version != "" {
		evidence, descriptor, found, err := records.verifier.Promoted(ctx, records.repository, publication.Release, version)
		promoted, _, err := decoded[cijobs.Publication]("the promotion of "+version, evidence, descriptor, found, err)
		if err != nil {
			return err
		}
		if promoted != nil && promoted.Commit != publication.Commit {
			return fmt.Errorf("%s is recorded as promoted at %s, and a version never moves", version, promoted.Commit)
		}
		if promoted == nil {
			if _, err := product.MarkPromoted(ctx, recorder.repository, publication.Release, version, data, recorder.sign(ctx)); err != nil {
				return fmt.Errorf("record the promotion of %s: %w", version, err)
			}
		}
	}
	if unrecorded {
		if _, err := product.MarkPublished(ctx, recorder.repository, publication.Release, publication.Package, data, recorder.sign(ctx)); err != nil {
			return fmt.Errorf("record the publication of %s: %w", publication.Release, err)
		}
	}
	return nil
}

// consumedCommand records that an external application used a public package.
func consumedCommand() *cobra.Command {
	var trustedRoot string
	var record bool
	command := &cobra.Command{
		Use:   "consumed RELEASE COMMIT ROLE",
		Short: "Record that an external application used a platform's public package on its role",
		Long: "After a fresh external application on ROLE resolved COMMIT of the public " +
			"SDK repository, held it in its lockfile, built and ran, read the " +
			"publication of the release's package at this job's revision and require " +
			"it to name COMMIT. With --record, protected main records the consumption " +
			"in the product store beside the publication. Only a success is recorded, " +
			"and the first one for a package on a role stands, so a package whose " +
			"public consumer failed has no such record until one passes. A platform's " +
			"package is consumed on the role that hosts its target. The release for " +
			"every platform records no consumer: it joins consumed packages, and its " +
			"joined package runs on each role before a version names it.",
		Args: cobra.ExactArgs(3),
		RunE: func(cmd *cobra.Command, args []string) error {
			release, commit, host := args[0], args[1], args[2]
			attempt, err := attemptOfJob("a consumption")
			if err != nil {
				return err
			}
			delivery, records, err := delivered(cmd.Context(), trustedRoot, release, attempt.revision)
			if err != nil {
				return err
			}
			roles := delivery.Roles(catalog.Hosts)
			if len(roles) == 0 {
				return fmt.Errorf("%s joins the platforms' packages and records no consumer of its own", release)
			}
			if !slices.Contains(roles, host) {
				return fmt.Errorf("%s hosts no target of %s, which is for %v", host, release, delivery.Targets)
			}
			if delivery.Publication == nil {
				return fmt.Errorf("the package %s of %s has no record of its publication", delivery.Package, release)
			}
			if delivery.Publication.Commit != commit {
				return fmt.Errorf("%s is published at %s, not %s", delivery.Publication.Tag, delivery.Publication.Commit, commit)
			}
			if _, recorded := delivery.Consumed[host]; !recorded && record {
				recorder, err := newRecorder(records.verifier, false)
				if err != nil {
					return err
				}
				data, err := json.Marshal(cijobs.Consumption{
					Release: release, Package: delivery.Package, Commit: commit, Role: host,
					Revision: attempt.revision, Run: attempt.run, Attempt: attempt.attempt,
				})
				if err != nil {
					return err
				}
				if _, err := product.MarkConsumed(cmd.Context(), recorder.repository, release, delivery.Package, host, data, recorder.sign(cmd.Context())); err != nil {
					return fmt.Errorf("record the consumption of %s on %s: %w", release, host, err)
				}
				if delivery, _, err = delivered(cmd.Context(), trustedRoot, release, attempt.revision); err != nil {
					return err
				}
			}
			return printJSON(cmd, delivery)
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&record, "record", false, "Record the consumption in the product store, signed with the job's identity and written with the registry credentials in COLLIDER_REGISTRY_USER and COLLIDER_REGISTRY_TOKEN")
	return command
}

// publicationCommand reads what the store holds for a release at a revision.
func publicationCommand() *cobra.Command {
	var trustedRoot string
	var githubOutput bool
	command := &cobra.Command{
		Use:   "publication RELEASE REVISION",
		Short: "Print a release's qualification, publication and consumption at a revision",
		Long: "Read from the product store, verifying each proof, the qualification of a " +
			"release at a revision and the publication of the package the " +
			"qualification names, with the public reference and the commit an " +
			"application pins. For a platform's package, read also the record of an " +
			"external application on the role that hosts its target. For the release " +
			"that joins every platform under one version, read instead the same for " +
			"each platform package it joins, at the same revision, and say whether it " +
			"is ready to be published: every such package is qualified as the bytes it " +
			"joins, is public and was consumed. Print them, and fail naming each " +
			"record the store lacks: a qualified release whose package was not " +
			"published, or a platform's package whose public consumer did not pass, is " +
			"not complete. With --github-output a release that lacks records is no " +
			"failure: the step's outputs say what a publisher has left to do.",
		Args: cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			delivery, _, err := delivered(cmd.Context(), trustedRoot, args[0], args[1])
			if err != nil {
				return err
			}
			if err := printJSON(cmd, delivery); err != nil {
				return err
			}
			if githubOutput {
				return stepOutputs(map[string]string{
					"package": delivery.Package, "ready": strconv.FormatBool(delivery.Ready), "complete": strconv.FormatBool(delivery.Complete()),
				})
			}
			if !delivery.Complete() {
				return fmt.Errorf("%s at %s: %s", args[0], args[1], strings.Join(delivery.Missing, "; "))
			}
			return nil
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&githubOutput, "github-output", false, "Also write the package digest and whether the release is ready and complete as this step's package, ready and complete outputs, and succeed while records are missing")
	return command
}

// A publicVersion is one version of the public repository and what the
// protected store records behind it.
type publicVersion struct {
	Version string `json:"version"`
	Commit  string `json:"commit"`
	// Promotion is the digest of the record that the version is a release
	// for every platform. A version published before promotions were
	// recorded has none, and stays listed so.
	Promotion   string              `json:"promotion,omitempty"`
	Publication *cijobs.Publication `json:"publication,omitempty"`
}

// versionsCommand reconciles the public versions with the store's records.
func versionsCommand() *cobra.Command {
	var trustedRoot string
	command := &cobra.Command{
		Use:   "versions",
		Short: "List the public SDK versions and the promotion recorded behind each",
		Long: "List every version the public SDK repository publishes, oldest first, " +
			"with the commit it names, and read from the product store, verifying each " +
			"proof, the promotion recorded for it: the release it exposes, the " +
			"revision and qualification it was published under, and the platform " +
			"packages it joins, each with its own public reference. A version " +
			"published before promotions were recorded is listed without one, so " +
			"what the store cannot account for stays visible. Fail when a promotion " +
			"names another commit than the public version: a version never moves.",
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
			commits, err := publicTags(cmd.Context(), "0.*")
			if err != nil {
				return err
			}
			var versions []publicVersion
			for version, commit := range commits {
				if cijobs.IsVersion(version) {
					versions = append(versions, publicVersion{Version: version, Commit: commit})
				}
			}
			minor := func(version publicVersion) int {
				number, _ := strconv.Atoi(strings.Split(version.Version, ".")[1])
				return number
			}
			slices.SortFunc(versions, func(a, b publicVersion) int { return minor(a) - minor(b) })
			var moved []string
			for index := range versions {
				version := &versions[index]
				evidence, descriptor, found, err := verifier.Promoted(cmd.Context(), repository, catalog.VersionedRelease, version.Version)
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
