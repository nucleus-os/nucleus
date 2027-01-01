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
	"sync"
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
	productType = "application/vnd.bitmeadow.task-product"
	configType  = "application/vnd.bitmeadow.task-product.config.v1+json"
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

// Uploads belongs to one repository in one job. Share even in-flight
// checks for identical content. Never cache an unsuccessful write.
type Uploads struct {
	target oras.Target
	blobs  sync.Map
}

func NewUploads(target oras.Target) *Uploads { return &Uploads{target: target} }

func (u *Uploads) ensure(ctx context.Context, d oci.Descriptor, push func() error) error {
	done := make(chan struct{})
	for {
		prior, loaded := u.blobs.LoadOrStore(d.Digest, done)
		if !loaded {
			break
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-prior.(chan struct{}):
			if current, ok := u.blobs.Load(d.Digest); ok && current == prior {
				return nil
			}
		}
	}
	err := whileTransient(ctx, func() error {
		exists, err := u.target.Exists(ctx, d)
		if err != nil || exists {
			return err
		}
		return push()
	})
	if errors.Is(err, errdef.ErrAlreadyExists) {
		err = nil
	}
	if err != nil {
		u.blobs.Delete(d.Digest)
	}
	close(done)
	return err
}

type Staged struct {
	target   oras.Target
	tag      string
	metadata Metadata
	size     int64
}

func (s *Staged) Size() int64 { return s.size }

// Stage uploads only content-addressed blobs. Signing and visibility
// wait for all prerequisites to settle.
func (u *Uploads) Stage(ctx context.Context, key string, outputs map[string]Output) (*Staged, error) {
	tag, err := taskTag(key)
	if err != nil {
		return nil, err
	}
	empty := oci.DescriptorEmptyJSON
	if err := u.ensure(ctx, empty, func() error { return u.target.Push(ctx, empty, bytes.NewReader(empty.Data)) }); err != nil {
		return nil, err
	}
	staged := &Staged{target: u.target, tag: tag, metadata: Metadata{TaskKey: key, Outputs: make(map[string]oci.Descriptor, len(outputs))}}
	for name, out := range outputs {
		d, err := u.pushFile(ctx, out)
		if err != nil {
			return nil, fmt.Errorf("push output %q: %w", name, err)
		}
		staged.metadata.Outputs[name] = d
		staged.size += d.Size
	}
	return staged, nil
}

// Publish compares signed results independently of when or in which
// batch they were signed. A single tag write exposes result and proof.
func (s *Staged) Publish(ctx context.Context, verify func(oci.Descriptor, []byte) (Metadata, error), sign func(digest.Digest) ([]byte, error)) (oci.Descriptor, error) {
	subject, err := s.metadata.subject()
	if err != nil {
		return oci.Descriptor{}, err
	}
	existing, err := s.target.Resolve(ctx, s.tag)
	switch {
	case err == nil:
		data, err := proofBytes(ctx, s.target, existing)
		if err != nil {
			return oci.Descriptor{}, err
		}
		prior, err := verify(existing, data)
		if err == nil {
			previous, err := prior.subject()
			if err != nil {
				return oci.Descriptor{}, err
			}
			if previous != subject {
				return oci.Descriptor{}, fmt.Errorf("task %s produced %s, already published as %s", s.metadata.TaskKey, subject, previous)
			}
			return existing, nil
		}
		if !errors.Is(err, ErrUnproven) {
			return oci.Descriptor{}, err
		}
	case !errors.Is(err, errdef.ErrNotFound):
		return oci.Descriptor{}, err
	}
	proof, err := sign(subject)
	if err != nil {
		return oci.Descriptor{}, err
	}
	if len(proof) == 0 {
		return oci.Descriptor{}, fmt.Errorf("missing signed bundle")
	}
	data, err := s.metadata.encode(proof)
	if err != nil {
		return oci.Descriptor{}, err
	}
	descriptor := content.NewDescriptorFromBytes(oci.MediaTypeImageManifest, data)
	err = whileTransient(ctx, func() error {
		if remote, ok := s.target.(registry.ReferencePusher); ok {
			return remote.PushReference(ctx, descriptor, bytes.NewReader(data), s.tag)
		}
		if _, err := pushBytes(ctx, s.target, descriptor.MediaType, data); err != nil {
			return err
		}
		return s.target.Tag(ctx, descriptor, s.tag)
	})
	return descriptor, err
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

func (u *Uploads) pushFile(ctx context.Context, output Output) (oci.Descriptor, error) {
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
	err = u.ensure(ctx, descriptor, func() error {
		file, err := os.Open(output.Path)
		if err != nil {
			return err
		}
		defer file.Close()
		return u.target.Push(ctx, descriptor, file)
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
	metadata, err := verifier.Verify(ctx, repository, subject, data, key)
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
	if key != "" && metadata.TaskKey != key {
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
