package product

import (
	"context"
	"fmt"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
)

// A candidate binds a protected push to its tested inputs. Keep the type,
// media and tag separate from qualification so even a valid candidate proof
// cannot authorize delivery.
const (
	candidateType  = "application/vnd.bitmeadow.tested-candidate"
	candidateMedia = candidateType + "+json"
)

// MarkCandidate records the attempt's tested evidence for discovery by
// revision. Qualification pins the returned manifest digest across jobs.
func MarkCandidate(ctx context.Context, target oras.Target, revision string, data []byte,
	sign func(string, digest.Digest) ([]byte, error)) (oci.Descriptor, error) {
	if !revisionName.MatchString(revision) {
		return oci.Descriptor{}, fmt.Errorf("invalid candidate revision %q", revision)
	}
	tag := "candidate-" + revision
	r := record{artifactType: candidateType, detail: detailed(candidateMedia, data),
		annotations: map[string]string{revisionAnnotation: revision}}
	return r.write(ctx, target, tag, data, func(subject digest.Digest) ([]byte, error) {
		return sign(tag, subject)
	})
}

// Candidate verifies the protected push's signed candidate at revision.
func (v *Verifier) Candidate(ctx context.Context, target oras.ReadOnlyTarget, revision string) ([]byte, oci.Descriptor, bool, error) {
	return candidate(ctx, target, revision, v.checkBundle)
}

func candidate(ctx context.Context, target oras.ReadOnlyTarget, revision string,
	check func([]byte, digest.Digest) error) ([]byte, oci.Descriptor, bool, error) {
	if !revisionName.MatchString(revision) {
		return nil, oci.Descriptor{}, false, fmt.Errorf("invalid candidate revision %q", revision)
	}
	r, d, found, err := readRecord(ctx, target, "candidate-"+revision, candidateType, check)
	if err != nil || !found {
		return nil, oci.Descriptor{}, false, err
	}
	if r.detail == nil || r.detail.MediaType != candidateMedia || len(r.annotations) != 1 || r.annotations[revisionAnnotation] != revision {
		return nil, oci.Descriptor{}, false, fmt.Errorf("wrong candidate for %s", revision)
	}
	data, err := r.read(ctx, target)
	return data, d, err == nil, err
}
