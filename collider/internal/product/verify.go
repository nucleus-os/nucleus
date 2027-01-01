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
	// identity is the verification workflow on protected main. It signs
	// what a push builds and the evidence that it was tested.
	identity verify.CertificateIdentity
	// qualifier is the qualification workflow on protected main. It signs
	// only what a tested revision still owes a release: that a product was
	// built twice alike, that a release met every requirement, and the closed
	// inventory of the attempt that found so.
	qualifier verify.CertificateIdentity
	// sweeper is the sweep workflow on protected main. It signs only the
	// inventory of what it rebuilt, and nothing a build reuses.
	sweeper verify.CertificateIdentity
	// deliverer is the delivery workflow on protected main. It signs only
	// what became of a package protected main qualified: that it is public,
	// that an application used it and that a version names it.
	deliverer verify.CertificateIdentity
}

// workflowIdentity is a workflow of this repository running on protected main.
func workflowIdentity(file string) (verify.CertificateIdentity, error) {
	return verify.NewShortCertificateIdentity(
		"https://token.actions.githubusercontent.com", "",
		"https://github.com/bitmeadowhq/bitmeadow/.github/workflows/"+file+"@refs/heads/main", "",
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
	return newVerifier(trusted)
}

// newVerifier accepts what this repository's workflows signed on protected
// main under trusted, each only for the records that are its own.
func newVerifier(trusted root.TrustedMaterial) (*Verifier, error) {
	verifier, err := verify.NewVerifier(trusted, verify.WithObserverTimestamps(1), verify.WithTransparencyLog(1))
	if err != nil {
		return nil, err
	}
	identity, err := workflowIdentity("ci.yml")
	if err != nil {
		return nil, err
	}
	qualifier, err := workflowIdentity("qualify.yml")
	if err != nil {
		return nil, err
	}
	sweeper, err := workflowIdentity("reproduce.yml")
	if err != nil {
		return nil, err
	}
	deliverer, err := workflowIdentity("deliver.yml")
	if err != nil {
		return nil, err
	}
	return &Verifier{sigstore: verifier, identity: identity, qualifier: qualifier, sweeper: sweeper, deliverer: deliverer}, nil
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
	_, err := v.checkBundleOf(v.identity, data, subject)
	return err
}

// checkSweepBundle accepts the sweep workflow's proof of subject.
func (v *Verifier) checkSweepBundle(data []byte, subject digest.Digest) error {
	_, err := v.checkBundleOf(v.sweeper, data, subject)
	return err
}

// checkDeliveryBundle accepts the delivery workflow's proof of subject.
func (v *Verifier) checkDeliveryBundle(data []byte, subject digest.Digest) error {
	_, err := v.checkBundleOf(v.deliverer, data, subject)
	return err
}

// checkDelivered accepts the proof of a record of a delivery. The delivery
// workflow signs them. The verification workflow signed those of the
// versions it once published itself, and they stay the record of what
// stands behind each.
func (v *Verifier) checkDelivered(data []byte, subject digest.Digest) error {
	return v.checkOwn(v.checkDeliveryBundle, data, subject)
}

// checkQualificationBundle accepts the qualification workflow's proof of
// subject.
func (v *Verifier) checkQualificationBundle(data []byte, subject digest.Digest) error {
	_, err := v.checkBundleOf(v.qualifier, data, subject)
	return err
}

// checkQualified accepts the proof of a record of a qualification. The
// qualification workflow signs them. The verification workflow signed those
// it once made itself: the products they compared have not changed, so a
// release still stands on them.
func (v *Verifier) checkQualified(data []byte, subject digest.Digest) error {
	return v.checkOwn(v.checkQualificationBundle, data, subject)
}

// checkOwn accepts the proof own does, or the verification workflow's, which
// signed the record before its workflow was apart. It reports own's reason.
func (v *Verifier) checkOwn(own func([]byte, digest.Digest) error, data []byte, subject digest.Digest) error {
	err := own(data, subject)
	if err == nil || v.checkBundle(data, subject) == nil {
		return nil
	}
	return err
}

// checkBundleOf accepts identity's proof of subject and returns the
// invocation its provenance names.
func (v *Verifier) checkBundleOf(identity verify.CertificateIdentity, data []byte, subject digest.Digest) (string, error) {
	var proof bundle.Bundle
	if err := json.Unmarshal(data, &proof); err != nil {
		return "", err
	}
	sum, err := hex.DecodeString(subject.Encoded())
	if err != nil {
		return "", err
	}
	return v.acceptsFrom(identity, &proof, sum)
}

// Producer verifies the product stored under key and returns the invocation
// its accepted provenance names: the address of the hosted run attempt that
// built it. The answer says where the product came from and grants nothing.
func (v *Verifier) Producer(ctx context.Context, repository *remote.Repository, key string) (string, error) {
	tag, err := taskTag(key)
	if err != nil {
		return "", err
	}
	subject, data, err := fetchManifest(ctx, repository, tag)
	if err != nil {
		return "", err
	}
	metadata, err := v.Verify(ctx, repository, subject, data, key)
	if err != nil {
		return "", err
	}
	var manifest oci.Manifest
	if err := json.Unmarshal(data, &manifest); err != nil {
		return "", err
	}
	if manifest.ArtifactType != signedType {
		return v.prove(ctx, repository, subject)
	}
	signed, err := metadata.subject()
	if err != nil {
		return "", err
	}
	return v.checkBundleOf(v.identity, []byte(manifest.Annotations[bundleAnnotation]), signed)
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
// subject's digest, and returns the invocation it names.
func (verifier *Verifier) prove(ctx context.Context, repository *remote.Repository, subject oci.Descriptor) (string, error) {
	referrers, err := registry.Referrers(ctx, repository, subject, "")
	if err != nil {
		return "", fmt.Errorf("discover proofs for %s: %w", subject.Digest, err)
	}

	var rejected []error
	for _, referrer := range referrers {
		invocation, err := verifier.verifyReferrer(ctx, repository, subject, referrer)
		if err != nil {
			rejected = append(rejected, fmt.Errorf("proof %s: %w", referrer.Digest, err))
			continue
		}
		return invocation, nil
	}
	return "", errors.Join(append([]error{fmt.Errorf("%w: no verified provenance for %s", ErrUnproven, subject.Digest)}, rejected...)...)
}

func (verifier *Verifier) verifyReferrer(ctx context.Context, repository *remote.Repository, subject, referrer oci.Descriptor) (string, error) {
	var manifest oci.Manifest
	if err := fetchProofJSON(ctx, repository, referrer, &manifest); err != nil {
		return "", err
	}
	if manifest.Subject == nil || manifest.Subject.Digest != subject.Digest {
		return "", fmt.Errorf("referrer does not name %s", subject.Digest)
	}
	digest, err := hex.DecodeString(subject.Digest.Encoded())
	if err != nil {
		return "", err
	}
	var rejected []error
	for _, layer := range manifest.Layers {
		var proof bundle.Bundle
		if err := fetchProofJSON(ctx, repository, layer, &proof); err != nil {
			rejected = append(rejected, err)
			continue
		}
		invocation, err := verifier.accepts(&proof, digest)
		if err != nil {
			rejected = append(rejected, err)
			continue
		}
		return invocation, nil
	}
	return "", errors.Join(append([]error{fmt.Errorf("referrer has no accepted provenance bundle")}, rejected...)...)
}

// accepts verifies that proof is protected main's SLSA build provenance of
// the manifest whose SHA-256 is digest, and returns the invocation it names.
func (verifier *Verifier) accepts(proof verify.SignedEntity, digest []byte) (string, error) {
	return verifier.acceptsFrom(verifier.identity, proof, digest)
}

// acceptsFrom verifies that proof is identity's SLSA build provenance of the
// manifest whose SHA-256 is digest, and returns the invocation the
// provenance names: the hosted run attempt that signed it.
func (verifier *Verifier) acceptsFrom(identity verify.CertificateIdentity, proof verify.SignedEntity, digest []byte) (string, error) {
	result, err := verifier.sigstore.Verify(proof, verify.NewPolicy(
		verify.WithArtifactDigest("sha256", digest),
		verify.WithCertificateIdentity(identity),
	))
	if err != nil {
		return "", err
	}
	if result.Statement == nil || result.Statement.GetPredicateType() != "https://slsa.dev/provenance/v1" {
		return "", fmt.Errorf("bundle lacks SLSA build provenance")
	}
	metadata := result.Statement.GetPredicate().GetFields()["runDetails"].GetStructValue().GetFields()["metadata"]
	return metadata.GetStructValue().GetFields()["invocationId"].GetStringValue(), nil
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
