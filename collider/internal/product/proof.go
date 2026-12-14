package product

import (
	"context"
	"encoding/json"
	"fmt"
	"time"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2/errdef"
	"oras.land/oras-go/v2/registry/remote"
)

// A batch shares its proof blobs. Each manifest gets an independent
// referrer, visibility check and tag.
type stagedProof struct {
	layer, config oci.Descriptor
}

func stageProof(ctx context.Context, repository *remote.Repository, bundle []byte) (stagedProof, error) {
	var header struct {
		MediaType string `json:"mediaType"`
	}
	if err := json.Unmarshal(bundle, &header); err != nil || header.MediaType == "" {
		return stagedProof{}, fmt.Errorf("the proof is not a Sigstore bundle")
	}
	layer, err := pushBytes(ctx, repository, header.MediaType, bundle)
	if err != nil {
		return stagedProof{}, err
	}
	config, err := pushBytes(ctx, repository, oci.MediaTypeEmptyJSON, []byte("{}"))
	if err != nil {
		return stagedProof{}, err
	}
	return stagedProof{layer, config}, nil
}

func (proof stagedProof) attach(ctx context.Context, repository *remote.Repository, subject digest.Digest, limit, poll time.Duration) error {
	var descriptor oci.Descriptor
	err := waitVisible(ctx, limit, poll, func() error {
		var err error
		descriptor, err = repository.Resolve(ctx, subject.String())
		return err
	}, errdef.ErrNotFound)
	if err != nil {
		return fmt.Errorf("resolve proof subject %s: %w", subject, err)
	}
	manifest := oci.Manifest{
		MediaType:    oci.MediaTypeImageManifest,
		ArtifactType: proof.layer.MediaType,
		Config:       proof.config,
		Layers:       []oci.Descriptor{proof.layer},
		Subject:      &descriptor,
		Annotations:  map[string]string{"dev.sigstore.bundle.predicateType": "https://slsa.dev/provenance/v1"},
	}
	manifest.SchemaVersion = 2
	data, err := json.Marshal(manifest)
	if err != nil {
		return err
	}
	if _, err := pushBytes(ctx, repository, oci.MediaTypeImageManifest, data); err != nil {
		return fmt.Errorf("attach proof to %s: %w", subject, err)
	}
	return nil
}
