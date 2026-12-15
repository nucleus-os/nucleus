package product

import (
	"bytes"
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
	"oras.land/oras-go/v2/content"
	"oras.land/oras-go/v2/errdef"
	"oras.land/oras-go/v2/registry"
	"oras.land/oras-go/v2/registry/remote"
)

const (
	productType = "application/vnd.nucleus.task-product"
	configType  = "application/vnd.nucleus.task-product.config.v1+json"
)

type Metadata struct {
	TaskKey string                    `json:"taskKey"`
	Outputs map[string]oci.Descriptor `json:"outputs"`
}

type VerifiedProduct struct {
	Manifest oci.Descriptor `json:"manifest"`
	Metadata
	// Resolved is how long finding the key's tag took, and Verified how long
	// verifying its proof and reading its metadata took. A lookup that fails
	// reports the time it spent before failing.
	Resolved time.Duration `json:"-"`
	Verified time.Duration `json:"-"`
}

type Output struct {
	Path      string
	MediaType string
	Digest    digest.Digest
}

func taskTag(key string) (string, error) {
	decoded, err := hex.DecodeString(key)
	if err != nil || len(decoded) != 32 || key != strings.ToLower(key) {
		return "", fmt.Errorf("invalid SHA-256 task key %q", key)
	}
	return "sha256-" + key, nil
}

// Staged holds the manifest for uploaded content. Only Publish can make
// it discoverable by task key.
type Staged struct {
	target   oras.Target
	key, tag string
	manifest []byte
	size     int64
}

// Size is the sum of the output sizes, including any deduplicated blobs.
func (s *Staged) Size() int64 { return s.size }

// Stage uploads only content-addressed blobs. A task can overlap this
// work with its prerequisites' publications without signing or tagging
// any result that depends on them.
func Stage(ctx context.Context, target oras.Target, key string, outputs map[string]Output) (*Staged, error) {
	tag, err := taskTag(key)
	if err != nil {
		return nil, err
	}
	staged := &Staged{target: target, key: key, tag: tag}
	metadata := Metadata{TaskKey: key, Outputs: make(map[string]oci.Descriptor, len(outputs))}
	names := make([]string, 0, len(outputs))
	for name := range outputs {
		names = append(names, name)
	}
	slices.Sort(names)
	layers := make([]oci.Descriptor, 0, len(names))
	for _, name := range names {
		descriptor, err := pushFile(ctx, target, outputs[name])
		if err != nil {
			return nil, fmt.Errorf("push output %q: %w", name, err)
		}
		metadata.Outputs[name] = descriptor
		staged.size += descriptor.Size
		layers = append(layers, descriptor)
	}
	configBytes, err := json.Marshal(metadata)
	if err != nil {
		return nil, err
	}
	config, err := pushBytes(ctx, target, configType, configBytes)
	if err != nil {
		return nil, err
	}
	manifest := oci.Manifest{MediaType: oci.MediaTypeImageManifest, ArtifactType: productType, Config: config, Layers: layers}
	manifest.SchemaVersion = 2
	staged.manifest, err = json.Marshal(manifest)
	if err != nil {
		return nil, err
	}
	return staged, nil
}

// Publish pushes the deterministic OCI manifest by digest, has prove
// attach the manifest's proof, and only then tags it, so the
// task tag never names a manifest without a proof, even when the publisher
// stops midway. A tag that already names a proven manifest decides the
// product: the same manifest is done, and another is a divergence. A tag whose
// manifest is unproven, because its publisher predates this order or its
// proof no longer verifies, names no product and is replaced.
func (s *Staged) Publish(ctx context.Context, proven func(oci.Descriptor) (bool, error), prove func(oci.Descriptor) error) (oci.Descriptor, error) {
	descriptor := content.NewDescriptorFromBytes(oci.MediaTypeImageManifest, s.manifest)
	existing, err := s.target.Resolve(ctx, s.tag)
	switch {
	case err == nil:
		decided, err := proven(existing)
		if err != nil {
			return oci.Descriptor{}, err
		}
		if decided {
			if existing.Digest != descriptor.Digest {
				return oci.Descriptor{}, fmt.Errorf("task %s produced %s, already published as %s", s.key, descriptor.Digest, existing.Digest)
			}
			return descriptor, nil
		}
	case !errors.Is(err, errdef.ErrNotFound):
		return oci.Descriptor{}, err
	}
	if _, err := pushBytes(ctx, s.target, descriptor.MediaType, s.manifest); err != nil {
		return oci.Descriptor{}, err
	}
	if err := prove(descriptor); err != nil {
		return oci.Descriptor{}, err
	}
	if err := whileTransient(ctx, func() error {
		// Repository.Tag fetches the manifest again. We still own the
		// exact bytes whose digest the signer just proved.
		if registryTarget, ok := s.target.(registry.ReferencePusher); ok {
			return registryTarget.PushReference(ctx, descriptor, bytes.NewReader(s.manifest), s.tag)
		}
		return s.target.Tag(ctx, descriptor, s.tag)
	}); err != nil {
		return oci.Descriptor{}, err
	}
	return descriptor, nil
}

func pushBytes(ctx context.Context, target oras.Target, mediaType string, data []byte) (oci.Descriptor, error) {
	var descriptor oci.Descriptor
	err := whileTransient(ctx, func() (err error) {
		descriptor, err = oras.PushBytes(ctx, target, mediaType, data)
		return err
	})
	if errors.Is(err, errdef.ErrAlreadyExists) {
		return content.NewDescriptorFromBytes(mediaType, data), nil
	}
	return descriptor, err
}

func pushFile(ctx context.Context, target oras.Target, output Output) (oci.Descriptor, error) {
	info, err := os.Stat(output.Path)
	if err != nil {
		return oci.Descriptor{}, err
	}
	if !info.Mode().IsRegular() || output.MediaType == "" {
		return oci.Descriptor{}, fmt.Errorf("expected a regular file with a media type")
	}
	sum, err := fileDigest(output.Path)
	if err != nil {
		return oci.Descriptor{}, err
	}
	if sum != output.Digest {
		return oci.Descriptor{}, fmt.Errorf("output changed after verification: got %s, expected %s", sum, output.Digest)
	}
	descriptor := oci.Descriptor{MediaType: output.MediaType, Digest: sum, Size: info.Size()}
	// Each attempt opens the file anew: the HTTP client closes an upload's
	// body once it has sent it.
	err = whileTransient(ctx, func() error {
		file, err := os.Open(output.Path)
		if err != nil {
			return err
		}
		defer file.Close()
		return target.Push(ctx, descriptor, file)
	})
	if err != nil && !errors.Is(err, errdef.ErrAlreadyExists) {
		return oci.Descriptor{}, err
	}
	return descriptor, nil
}

func fileDigest(path string) (digest.Digest, error) {
	file, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	return digest.FromReader(file)
}

// Lookup verifies a product without fetching its output layers.
func (verifier *Verifier) Lookup(ctx context.Context, repository *remote.Repository, key string) (VerifiedProduct, error) {
	tag, err := taskTag(key)
	if err != nil {
		return VerifiedProduct{}, err
	}
	started := time.Now()
	subject, data, err := fetchManifest(ctx, repository, tag)
	found := VerifiedProduct{Resolved: time.Since(started)}
	if err != nil {
		return found, err
	}
	started = time.Now()
	if proof, ok := ctx.Value(verificationKey{}).(*Requests); ok {
		ctx = context.WithValue(ctx, requestsKey{}, proof)
	}
	err = verifier.prove(ctx, repository, subject)
	var metadata Metadata
	if err == nil {
		metadata, err = readMetadata(ctx, repository, data, key)
	}
	found.Verified = time.Since(started)
	if err != nil {
		return found, err
	}
	found.Manifest, found.Metadata = subject, metadata
	return found, nil
}

// Fetch the tag and its manifest in one request. Bind the bounded bytes
// to the descriptor before verifying the proof and interpreting metadata.
func fetchManifest(ctx context.Context, repository registry.ReferenceFetcher, tag string) (oci.Descriptor, []byte, error) {
	desc, body, err := repository.FetchReference(ctx, tag)
	if body != nil {
		defer body.Close()
	}
	subject, err := manifestDescriptor(desc, err)
	if err != nil {
		return oci.Descriptor{}, nil, fmt.Errorf("%s: %w", tag, err)
	}
	if subject.Size < 0 || subject.Size > maxProofBytes {
		return oci.Descriptor{}, nil, fmt.Errorf("manifest %s exceeds size limit", subject.Digest)
	}
	data, err := content.ReadAll(body, subject)
	return subject, data, err
}

func readMetadata(ctx context.Context, source content.Fetcher, data []byte, key string) (Metadata, error) {
	var manifest oci.Manifest
	if err := json.Unmarshal(data, &manifest); err != nil {
		return Metadata{}, err
	}
	if manifest.SchemaVersion != 2 || manifest.ArtifactType != productType || manifest.Config.MediaType != configType {
		return Metadata{}, fmt.Errorf("unexpected task product format")
	}
	var metadata Metadata
	if err := fetchProofJSON(ctx, source, manifest.Config, &metadata); err != nil {
		return Metadata{}, err
	}
	if metadata.TaskKey != key {
		return Metadata{}, fmt.Errorf("product names task %s, expected %s", metadata.TaskKey, key)
	}
	for name, output := range metadata.Outputs {
		if err := output.Digest.Validate(); err != nil {
			return Metadata{}, fmt.Errorf("output %q: %w", name, err)
		}
		if output.Digest.Algorithm() != digest.SHA256 || output.Size < 0 || output.MediaType == "" {
			return Metadata{}, fmt.Errorf("output %q has invalid layer metadata", name)
		}
		if !slices.ContainsFunc(manifest.Layers, func(layer oci.Descriptor) bool {
			return layer.Digest == output.Digest && layer.Size == output.Size && layer.MediaType == output.MediaType
		}) {
			return Metadata{}, fmt.Errorf("output %q is absent from manifest layers", name)
		}
	}
	return metadata, nil
}

// Materialize verifies the complete output before replacing the destination.
func Materialize(ctx context.Context, source content.Fetcher, descriptor oci.Descriptor, destination string) error {
	reader, err := source.Fetch(ctx, descriptor)
	if err != nil {
		return err
	}
	defer reader.Close()
	staging, err := os.CreateTemp(filepath.Dir(destination), ".collider-product-*")
	if err != nil {
		return err
	}
	defer os.Remove(staging.Name())
	verified := content.NewVerifyReader(reader, descriptor)
	_, copyErr := io.Copy(staging, verified)
	closeErr := staging.Close()
	if err := errors.Join(copyErr, closeErr, verified.Verify()); err != nil {
		return err
	}
	return os.Rename(staging.Name(), destination)
}
