package product

import (
	"context"
	"fmt"
	"regexp"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
)

// A tests record says which of Collider's own test packages passed on a
// system, each under the key of everything its tests are built from and
// read. It is tagged by the system alone and replaced by each push that ran
// some of them, so it always covers one revision whole: a package whose key
// it does not hold has to run. The verdict of a push writes it, after the
// job that ran the tests ended well, and a reader accepts only protected
// main's proof, so what a pull request ran stands for nothing.
const (
	testedType       = "application/vnd.bitmeadow.collider-tests"
	testedMedia      = "application/vnd.bitmeadow.collider-tests+json"
	systemAnnotation = "cloud.bitmeadow.system"
)

var systemName = regexp.MustCompile(`^[a-z]{1,32}$`)

func testedTag(system string) (string, error) {
	if !systemName.MatchString(system) {
		return "", fmt.Errorf("invalid system %q", system)
	}
	return "collider-tests-" + system, nil
}

func tested(system, revision string, passed *oci.Descriptor) record {
	return record{
		artifactType: testedType,
		annotations:  map[string]string{systemAnnotation: system, revisionAnnotation: revision},
		detail:       passed,
	}
}

// MarkTested records passed, the listing of what passed on system at
// revision, and returns the manifest that holds the record. sign signs the
// record's digest with the job's identity, for the tag that will carry it.
func MarkTested(ctx context.Context, target oras.Target, system, revision string, passed []byte,
	sign func(tag string, subject digest.Digest) ([]byte, error)) (oci.Descriptor, error) {
	tag, err := testedTag(system)
	if err != nil {
		return oci.Descriptor{}, err
	}
	if !revisionName.MatchString(revision) {
		return oci.Descriptor{}, fmt.Errorf("invalid revision %q", revision)
	}
	return tested(system, revision, detailed(testedMedia, passed)).write(ctx, target, tag, passed,
		func(subject digest.Digest) ([]byte, error) { return sign(tag, subject) })
}

// Tested returns the listing of the record, which check accepts, of what
// passed on system, with the manifest that holds it. A record of another
// system under the tag is no record.
func Tested(ctx context.Context, target oras.ReadOnlyTarget, system string,
	check func(proof []byte, subject digest.Digest) error) ([]byte, oci.Descriptor, bool, error) {
	tag, err := testedTag(system)
	if err != nil {
		return nil, oci.Descriptor{}, false, err
	}
	found, descriptor, ok, err := readRecord(ctx, target, tag, testedType, check)
	if err != nil || !ok {
		return nil, oci.Descriptor{}, false, err
	}
	if found.detail == nil || found.detail.MediaType != testedMedia || len(found.annotations) != 2 ||
		found.annotations[systemAnnotation] != system || !revisionName.MatchString(found.annotations[revisionAnnotation]) {
		return nil, oci.Descriptor{}, false, nil
	}
	passed, err := found.read(ctx, target)
	if err != nil {
		return nil, oci.Descriptor{}, false, err
	}
	return passed, descriptor, true, nil
}

// Tested returns the listing protected main recorded of what passed on
// system, with the manifest that holds it.
func (v *Verifier) Tested(ctx context.Context, target oras.ReadOnlyTarget, system string) ([]byte, oci.Descriptor, bool, error) {
	return Tested(ctx, target, system, v.checkBundle)
}
