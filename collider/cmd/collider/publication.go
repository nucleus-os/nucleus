package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os/exec"
	"regexp"
	"strings"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
)

var commitName = regexp.MustCompile(`^[0-9a-f]{40}$`)

// A standing is what the protected store holds for a release at a revision:
// its qualification, and the publication and consumption of the package the
// qualification names.
type standing struct {
	Release       string               `json:"release"`
	Revision      string               `json:"revision"`
	Qualification string               `json:"qualification"`
	Package       string               `json:"package"`
	Publication   *cijobs.Publication  `json:"publication,omitempty"`
	Published     string               `json:"published,omitempty"`
	Consumptions  []cijobs.Consumption `json:"consumptions,omitempty"`
	Consumed      map[string]string    `json:"consumed,omitempty"`
	Missing       []string             `json:"missing"`
	qualification cijobs.Qualification
}

// stand reads a release's records at a revision. The package is known only
// from a qualification, so a release that is not qualified has no standing.
func stand(ctx context.Context, trustedRoot, release, revision string) (*standing, *product.Verifier, error) {
	if !commitName.MatchString(revision) {
		return nil, nil, fmt.Errorf("invalid revision %q", revision)
	}
	repository, err := productRepository(productStore)
	if err != nil {
		return nil, nil, err
	}
	verifier, err := product.NewVerifier(trustedRoot)
	if err != nil {
		return nil, nil, err
	}
	evidence, descriptor, found, err := verifier.Qualified(ctx, repository, release, revision)
	if err != nil {
		return nil, nil, err
	}
	if !found {
		return nil, nil, fmt.Errorf("%s is not qualified at %s: the protected store holds no qualification of it", release, revision)
	}
	stood := &standing{Release: release, Revision: revision, Qualification: descriptor.Digest.String(), Missing: []string{}}
	if err := json.Unmarshal(evidence, &stood.qualification); err != nil {
		return nil, nil, fmt.Errorf("read the qualification of %s: %w", release, err)
	}
	if stood.Package = packageDigest(stood.qualification); stood.Package == "" {
		return nil, nil, fmt.Errorf("the qualification of %s names no package", release)
	}
	published, descriptor, found, err := verifier.Published(ctx, repository, release, stood.Package)
	if err != nil {
		return nil, nil, err
	}
	if !found {
		stood.Missing = append(stood.Missing, fmt.Sprintf("the package %s has no record of its publication", stood.Package))
	} else {
		stood.Publication, stood.Published = new(cijobs.Publication), descriptor.Digest.String()
		if err := json.Unmarshal(published, stood.Publication); err != nil {
			return nil, nil, fmt.Errorf("read the publication of %s: %w", release, err)
		}
	}
	stood.Consumed = map[string]string{}
	for _, target := range stood.qualification.Targets {
		host := catalog.Hosts[target]
		consumed, descriptor, found, err := verifier.Consumed(ctx, repository, release, stood.Package, host)
		if err != nil {
			return nil, nil, err
		}
		if !found {
			stood.Missing = append(stood.Missing, fmt.Sprintf("the package %s has no record of an external application on %s", stood.Package, host))
			continue
		}
		var consumption cijobs.Consumption
		if err := json.Unmarshal(consumed, &consumption); err != nil {
			return nil, nil, fmt.Errorf("read the consumption of %s on %s: %w", release, host, err)
		}
		stood.Consumptions, stood.Consumed[host] = append(stood.Consumptions, consumption), descriptor.Digest.String()
	}
	return stood, verifier, nil
}

// publicCommit asks the public SDK repository what a tag resolves to.
func publicCommit(ctx context.Context, tag string) (string, error) {
	remote := "https://github.com/" + sdk.Repository + ".git"
	// An annotated tag lists its object and, peeled, the commit it names.
	out, err := exec.CommandContext(ctx, "git", "ls-remote", "--tags", remote, "refs/tags/"+tag, "refs/tags/"+tag+"^{}").Output()
	if err != nil {
		return "", fmt.Errorf("read %s from %s: %w", tag, remote, err)
	}
	commit := ""
	for line := range strings.Lines(string(out)) {
		if object, ref, ok := strings.Cut(strings.TrimSpace(line), "\t"); ok && (commit == "" || strings.HasSuffix(ref, "^{}")) {
			commit = object
		}
	}
	if !commitName.MatchString(commit) {
		return "", fmt.Errorf("%s does not publish %s", remote, tag)
	}
	return commit, nil
}

// publishedCommand records that a qualified release's package is public.
func publishedCommand() *cobra.Command {
	var trustedRoot string
	var record bool
	command := &cobra.Command{
		Use:   "published RELEASE COMMIT",
		Short: "Check a platform package's public reference and record its publication",
		Long: "Read the qualification of a platform's release at this job's revision, " +
			"derive the public reference its package digest names, " +
			"platform/TARGET/DIGEST, and require the public SDK repository to resolve " +
			"that reference to COMMIT. With --record, protected main records the " +
			"publication in the product store: the reference and the commit, bound to " +
			"the package digest and the qualification. The record is named by the " +
			"release and the package, and the first one stands: a later revision that " +
			"assembles the same bytes finds it, and one that names another commit fails.",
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
			stood, verifier, err := stand(cmd.Context(), trustedRoot, release, attempt.revision)
			if err != nil {
				return err
			}
			if len(stood.qualification.Targets) != 1 {
				return fmt.Errorf("%s is for %v: a platform package is for one target", release, stood.qualification.Targets)
			}
			target := stood.qualification.Targets[0]
			tag, err := cijobs.PlatformTag(target, stood.Package)
			if err != nil {
				return err
			}
			public, err := publicCommit(cmd.Context(), tag)
			if err != nil {
				return err
			}
			if public != commit {
				return fmt.Errorf("%s resolves to %s, not %s", tag, public, commit)
			}
			if stood.Publication != nil && stood.Publication.Commit != commit {
				return fmt.Errorf("%s is recorded as published at %s, and a published reference never moves", tag, stood.Publication.Commit)
			}
			if stood.Publication == nil {
				stood.Publication = &cijobs.Publication{
					Release: release, Target: target, Package: stood.Package, Repository: sdk.Repository, Tag: tag, Commit: commit,
					Revision: attempt.revision, Run: attempt.run, Attempt: attempt.attempt, Qualification: stood.Qualification,
				}
				stood.Missing = stood.Missing[1:]
				if record {
					recorder, err := newRecorder(verifier, false)
					if err != nil {
						return err
					}
					data, err := json.Marshal(stood.Publication)
					if err != nil {
						return err
					}
					descriptor, err := product.MarkPublished(cmd.Context(), recorder.repository, release, stood.Package, data, recorder.sign(cmd.Context()))
					if err != nil {
						return fmt.Errorf("record the publication of %s: %w", release, err)
					}
					stood.Published = descriptor.Digest.String()
				}
			}
			encoder := json.NewEncoder(cmd.OutOrStdout())
			encoder.SetIndent("", "  ")
			return encoder.Encode(stood)
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&record, "record", false, "Record the publication in the product store, signed with the job's identity and written with the registry credentials in COLLIDER_REGISTRY_USER and COLLIDER_REGISTRY_TOKEN")
	return command
}

// consumedCommand records that an external application used a public package.
func consumedCommand() *cobra.Command {
	var trustedRoot string
	var record bool
	command := &cobra.Command{
		Use:   "consumed RELEASE COMMIT ROLE",
		Short: "Record that an external application used a platform package on a role",
		Long: "After a fresh external application on ROLE resolved COMMIT of the public " +
			"SDK repository, held it in its lockfile, built and ran, read the " +
			"publication of the release's package at this job's revision and require " +
			"it to name COMMIT. With --record, protected main records the consumption " +
			"in the product store beside the publication. Only a success is recorded, " +
			"and the first one for a package on a role stands, so a package whose " +
			"public consumer failed has no such record until one passes.",
		Args: cobra.ExactArgs(3),
		RunE: func(cmd *cobra.Command, args []string) error {
			release, commit, host := args[0], args[1], args[2]
			if _, hosted := cijobs.Runners[host]; !hosted {
				return fmt.Errorf("no hosted runner has role %q", host)
			}
			attempt, err := attemptOfJob("a consumption")
			if err != nil {
				return err
			}
			stood, verifier, err := stand(cmd.Context(), trustedRoot, release, attempt.revision)
			if err != nil {
				return err
			}
			if stood.Publication == nil {
				return fmt.Errorf("the package %s of %s has no record of its publication", stood.Package, release)
			}
			if stood.Publication.Commit != commit {
				return fmt.Errorf("%s is published at %s, not %s", stood.Publication.Tag, stood.Publication.Commit, commit)
			}
			if _, recorded := stood.Consumed[host]; !recorded {
				consumption := cijobs.Consumption{
					Release: release, Package: stood.Package, Commit: commit, Role: host,
					Revision: attempt.revision, Run: attempt.run, Attempt: attempt.attempt,
				}
				stood.Consumptions = append(stood.Consumptions, consumption)
				wanted := fmt.Sprintf("the package %s has no record of an external application on %s", stood.Package, host)
				stood.Missing = slicesWithout(stood.Missing, wanted)
				if record {
					recorder, err := newRecorder(verifier, false)
					if err != nil {
						return err
					}
					data, err := json.Marshal(consumption)
					if err != nil {
						return err
					}
					descriptor, err := product.MarkConsumed(cmd.Context(), recorder.repository, release, stood.Package, host, data, recorder.sign(cmd.Context()))
					if err != nil {
						return fmt.Errorf("record the consumption of %s on %s: %w", release, host, err)
					}
					stood.Consumed[host] = descriptor.Digest.String()
				}
			}
			encoder := json.NewEncoder(cmd.OutOrStdout())
			encoder.SetIndent("", "  ")
			return encoder.Encode(stood)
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
	command := &cobra.Command{
		Use:   "publication RELEASE REVISION",
		Short: "Print a release's qualification, publication and consumption at a revision",
		Long: "Read from the product store, verifying each proof, the qualification of a " +
			"release at a revision, the publication of the package the qualification " +
			"names, with the public reference and the commit an application pins, and " +
			"the record of an external application on each role that hosts one of its " +
			"targets. Print them, and fail naming each record the store lacks: a " +
			"qualified release whose package was not published, or whose public " +
			"consumer did not pass, is not complete.",
		Args: cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			stood, _, err := stand(cmd.Context(), trustedRoot, args[0], args[1])
			if err != nil {
				return err
			}
			encoder := json.NewEncoder(cmd.OutOrStdout())
			encoder.SetIndent("", "  ")
			if err := encoder.Encode(stood); err != nil {
				return err
			}
			if len(stood.Missing) > 0 {
				return fmt.Errorf("%s at %s: %s", args[0], args[1], strings.Join(stood.Missing, "; "))
			}
			return nil
		},
	}
	command.Flags().StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	return command
}

// slicesWithout is values without each element equal to one.
func slicesWithout(values []string, one string) []string {
	kept := values[:0:0]
	for _, value := range values {
		if value != one {
			kept = append(kept, value)
		}
	}
	return kept
}
