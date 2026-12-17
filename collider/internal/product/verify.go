// Package product resolves and verifies immutable Collider products.
package product

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	digest "github.com/opencontainers/go-digest"
	"strings"

	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"github.com/sigstore/sigstore-go/pkg/bundle"
	"github.com/sigstore/sigstore-go/pkg/root"
	"github.com/sigstore/sigstore-go/pkg/verify"
	"oras.land/oras-go/v2/content"
	"oras.land/oras-go/v2/errdef"
	"oras.land/oras-go/v2/registry"
	"oras.land/oras-go/v2/registry/remote"
)

const maxProofBytes = 8 << 20

var (
	// ErrMissing reports that no product is published under a task key.
	ErrMissing = errors.New("product missing")
	// ErrUnproven reports a published product without an accepted proof, such
	// as an interrupted publication. Its owning role can rebuild and republish it.
	ErrUnproven = errors.New("product unproven")
)

type Verifier struct {
	sigstore *verify.Verifier
	identity verify.CertificateIdentity
	// sweeper is the sweep workflow on protected main. It signs only the
	// inventory of what it rebuilt, and nothing a build reuses.
	sweeper verify.CertificateIdentity
}

// workflowIdentity is a workflow of this repository running on protected main.
func workflowIdentity(file string) (verify.CertificateIdentity, error) {
	return verify.NewShortCertificateIdentity(
		"https://token.actions.githubusercontent.com", "",
		"https://github.com/nucleus-os/nucleus/.github/workflows/"+file+"@refs/heads/main", "",
	)
}

func NewVerifier(trustedRootPath string) (*Verifier, error) {
	var trusted *root.TrustedRoot
	var err error
	if trustedRootPath == "" {
		trusted, err = root.FetchTrustedRoot()
	} else {
		trusted, err = root.NewTrustedRootFromPath(trustedRootPath)
	}
	if err != nil {
		return nil, err
	}
	verifier, err := verify.NewVerifier(trusted, verify.WithObserverTimestamps(1), verify.WithTransparencyLog(1))
	if err != nil {
		return nil, err
	}
	identity, err := workflowIdentity("ci.yml")
	if err != nil {
		return nil, err
	}
	sweeper, err := workflowIdentity("reproduce.yml")
	if err != nil {
		return nil, err
	}
	return &Verifier{sigstore: verifier, identity: identity, sweeper: sweeper}, nil
}

// Resolve authenticates a product by its registry reference.
func (v *Verifier) Resolve(ctx context.Context, repo *remote.Repository, reference string) (oci.Descriptor, error) {
	d, data, err := fetchManifest(ctx, repo, reference)
	if err != nil {
		return oci.Descriptor{}, err
	}
	var key string
	if strings.HasPrefix(reference, "sha256-") {
		key = strings.TrimPrefix(reference, "sha256-")
		if _, err := taskTag(key); err != nil {
			return oci.Descriptor{}, err
		}
	}
	if strings.HasPrefix(reference, "sha256:") && reference != d.Digest.String() {
		return oci.Descriptor{}, fmt.Errorf("wrong manifest for %s", reference)
	}
	if _, err := v.Verify(ctx, repo, d, data, key); err != nil {
		return oci.Descriptor{}, err
	}
	return d, nil
}

func (v *Verifier) checkBundle(data []byte, subject digest.Digest) error {
	return v.checkBundleOf(v.identity, data, subject)
}

// checkSweepBundle accepts the sweep workflow's proof of subject.
func (v *Verifier) checkSweepBundle(data []byte, subject digest.Digest) error {
	return v.checkBundleOf(v.sweeper, data, subject)
}

func (v *Verifier) checkBundleOf(identity verify.CertificateIdentity, data []byte, subject digest.Digest) error {
	var proof bundle.Bundle
	if err := json.Unmarshal(data, &proof); err != nil {
		return err
	}
	sum, err := hex.DecodeString(subject.Encoded())
	if err != nil {
		return err
	}
	return v.acceptsFrom(identity, &proof, sum)
}

// The descriptor remains untrusted until its provenance verifies.
func manifestDescriptor(subject oci.Descriptor, err error) (oci.Descriptor, error) {
	if errors.Is(err, errdef.ErrNotFound) {
		return oci.Descriptor{}, fmt.Errorf("resolve product: %w", ErrMissing)
	}
	if err != nil {
		return oci.Descriptor{}, fmt.Errorf("resolve product: %w", err)
	}
	if subject.MediaType != oci.MediaTypeImageManifest || subject.Digest.Validate() != nil || subject.Digest.Algorithm() != "sha256" {
		return oci.Descriptor{}, fmt.Errorf("unexpected product manifest %s (%s)", subject.Digest, subject.MediaType)
	}
	return subject, nil
}

// prove requires an attached provenance bundle that verifies for exactly
// subject's digest.
func (verifier *Verifier) prove(ctx context.Context, repository *remote.Repository, subject oci.Descriptor) error {
	referrers, err := registry.Referrers(ctx, repository, subject, "")
	if err != nil {
		return fmt.Errorf("discover proofs for %s: %w", subject.Digest, err)
	}

	var rejected []error
	for _, referrer := range referrers {
		if err := verifier.verifyReferrer(ctx, repository, subject, referrer); err != nil {
			rejected = append(rejected, fmt.Errorf("proof %s: %w", referrer.Digest, err))
			continue
		}
		return nil
	}
	return errors.Join(append([]error{fmt.Errorf("%w: no verified provenance for %s", ErrUnproven, subject.Digest)}, rejected...)...)
}

func (verifier *Verifier) verifyReferrer(ctx context.Context, repository *remote.Repository, subject, referrer oci.Descriptor) error {
	var manifest oci.Manifest
	if err := fetchProofJSON(ctx, repository, referrer, &manifest); err != nil {
		return err
	}
	if manifest.Subject == nil || manifest.Subject.Digest != subject.Digest {
		return fmt.Errorf("referrer does not name %s", subject.Digest)
	}
	digest, err := hex.DecodeString(subject.Digest.Encoded())
	if err != nil {
		return err
	}
	var rejected []error
	for _, layer := range manifest.Layers {
		var proof bundle.Bundle
		if err := fetchProofJSON(ctx, repository, layer, &proof); err != nil {
			rejected = append(rejected, err)
			continue
		}
		if err := verifier.accepts(&proof, digest); err != nil {
			rejected = append(rejected, err)
			continue
		}
		return nil
	}
	return errors.Join(append([]error{fmt.Errorf("referrer has no accepted provenance bundle")}, rejected...)...)
}

// accepts verifies that proof is protected main's SLSA build provenance of
// the manifest whose SHA-256 is digest.
func (verifier *Verifier) accepts(proof verify.SignedEntity, digest []byte) error {
	return verifier.acceptsFrom(verifier.identity, proof, digest)
}

// acceptsFrom verifies that proof is identity's SLSA build provenance of the
// manifest whose SHA-256 is digest.
func (verifier *Verifier) acceptsFrom(identity verify.CertificateIdentity, proof verify.SignedEntity, digest []byte) error {
	result, err := verifier.sigstore.Verify(proof, verify.NewPolicy(
		verify.WithArtifactDigest("sha256", digest),
		verify.WithCertificateIdentity(identity),
	))
	if err != nil {
		return err
	}
	if result.Statement == nil || result.Statement.GetPredicateType() != "https://slsa.dev/provenance/v1" {
		return fmt.Errorf("bundle lacks SLSA build provenance")
	}
	return nil
}

func proofBytes(ctx context.Context, repository content.Fetcher, descriptor oci.Descriptor) ([]byte, error) {
	if descriptor.Size < 0 || descriptor.Size > maxProofBytes {
		return nil, fmt.Errorf("proof object %s exceeds size limit", descriptor.Digest)
	}
	return content.FetchAll(ctx, repository, descriptor)
}

func fetchProofJSON(ctx context.Context, repository content.Fetcher, descriptor oci.Descriptor, output any) error {
	data, err := proofBytes(ctx, repository, descriptor)
	if err != nil {
		return err
	}
	return json.Unmarshal(data, output)
}
