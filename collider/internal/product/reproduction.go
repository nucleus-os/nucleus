package product

import (
	"context"
	"maps"

	digest "github.com/opencontainers/go-digest"
	"oras.land/oras-go/v2"
)

// A reproduction record says that protected main executed a task a second
// time, on another runner and in another directory, and every output had the
// digest of the product published under the task's key. It is tagged by key
// and names that product, so a record of other outputs says nothing about
// these. A run that publishes a product and stops before repeating it leaves
// no record, and a later run that reuses the product still owes the
// repetition. The record's type sets its signed subject apart from the
// product's own, so neither proof stands in for the other.
const (
	reproductionType     = "application/vnd.bitmeadow.task-reproduction"
	reproducedAnnotation = "cloud.bitmeadow.reproduced"
)

func reproductionTag(key string) (string, error) {
	tag, err := taskTag(key)
	if err != nil {
		return "", err
	}
	return "reproduced-" + tag, nil
}

// reproduction is the record that m's product was reproduced.
func (m Metadata) reproduction() (record, error) {
	subject, err := m.subject()
	if err != nil {
		return record{}, err
	}
	return record{
		artifactType: reproductionType,
		annotations:  map[string]string{keyAnnotation: m.TaskKey, reproducedAnnotation: subject.String()},
	}, nil
}

// MarkReproduced records that the product m names was reproduced, signed
// with the identity sign holds over the record's digest.
func MarkReproduced(ctx context.Context, target oras.Target, m Metadata, sign func(digest.Digest) ([]byte, error)) error {
	tag, err := reproductionTag(m.TaskKey)
	if err != nil {
		return err
	}
	stated, err := m.reproduction()
	if err != nil {
		return err
	}
	_, err = stated.write(ctx, target, tag, nil, sign)
	return err
}

// Reproduced returns the digest of the record, which check accepts, that the
// product m names was reproduced, and no digest when the store holds none.
// A record of another product, or one check rejects, is no record: the task
// is repeated and the record replaced.
func Reproduced(ctx context.Context, target oras.ReadOnlyTarget, m Metadata, check func(proof []byte, subject digest.Digest) error) (digest.Digest, error) {
	tag, err := reproductionTag(m.TaskKey)
	if err != nil {
		return "", err
	}
	stated, err := m.reproduction()
	if err != nil {
		return "", err
	}
	found, descriptor, ok, err := readRecord(ctx, target, tag, reproductionType, check)
	if err != nil || !ok || found.detail != nil || !maps.Equal(found.annotations, stated.annotations) {
		return "", err
	}
	return descriptor.Digest, nil
}

// Reproduced returns the digest of protected main's record that the product
// m names was reproduced, and no digest when there is none.
func (v *Verifier) Reproduced(ctx context.Context, target oras.ReadOnlyTarget, m Metadata) (digest.Digest, error) {
	return Reproduced(ctx, target, m, v.checkQualified)
}
