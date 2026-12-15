package product

import (
	"context"
	"encoding/json"
	"fmt"
	"sync"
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
	download      *bundleDownload
}

// A signing batch has one immutable bundle. Share its first successful
// registry read only within the batch. Each subject still discovers its
// own referrer and verifies the signed statement against its own digest.
type bundleDownload struct {
	repository *remote.Repository
	layer      oci.Descriptor
	mu         sync.Mutex
	data       []byte
}

func (b *bundleDownload) read(ctx context.Context, repository *remote.Repository, layer oci.Descriptor, output any) error {
	if b == nil || b.repository != repository || b.layer.Digest != layer.Digest ||
		b.layer.Size != layer.Size || b.layer.MediaType != layer.MediaType {
		return fetchProofJSON(ctx, repository, layer, output)
	}
	b.mu.Lock()
	if err := ctx.Err(); err != nil {
		b.mu.Unlock()
		return err
	}
	if b.data == nil {
		data, err := proofBytes(ctx, repository, layer)
		if err != nil {
			b.mu.Unlock()
			return err
		}
		b.data = data
	}
	data := b.data
	b.mu.Unlock()
	return json.Unmarshal(data, output)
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
	return stagedProof{layer: layer, config: config, download: &bundleDownload{repository: repository, layer: layer}}, nil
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
