package product

import (
	"context"
	"slices"
	"sync"
	"time"

	digest "github.com/opencontainers/go-digest"
	"oras.land/oras-go/v2/registry/remote"
)

type proofSubject struct {
	name   string
	digest digest.Digest
}

type proofQueue struct {
	mu   sync.Mutex
	last *proofBatch
}

const batchLimit = 16

type proofBatch struct {
	repository *remote.Repository
	subjects   []proofSubject
	sealed     bool
	full, done chan struct{}
	proof      stagedProof
	err        error
}

// The first caller signs immediately. While that bundle is in flight,
// the next caller collects ready manifests until its predecessor finishes,
// the batch fills or two seconds elapse. Every caller belongs to the same
// signing job. Its first request accounts for the shared registry writes.
func (q *proofQueue) stage(ctx context.Context, repository *remote.Repository, subject proofSubject,
	sign func(context.Context, *remote.Repository, []proofSubject) (stagedProof, error),
) (stagedProof, error) {
	if err := ctx.Err(); err != nil {
		return stagedProof{}, err
	}
	q.mu.Lock()
	prev := q.last
	if prev != nil && prev.repository == repository && !prev.sealed {
		prev.subjects = append(prev.subjects, subject)
		if len(prev.subjects) == batchLimit {
			prev.sealed = true
			close(prev.full)
		}
		q.mu.Unlock()
		select {
		case <-ctx.Done():
			// A withdrawn subject can leave the collection up until
			// signing takes ownership of the immutable list.
			q.mu.Lock()
			if !prev.sealed {
				if i := slices.Index(prev.subjects[1:], subject); i >= 0 {
					prev.subjects = slices.Delete(prev.subjects, i+1, i+2)
				}
			}
			q.mu.Unlock()
			return stagedProof{}, ctx.Err()
		case <-prev.done:
			return prev.proof, prev.err
		}
	}
	b := &proofBatch{repository: repository, subjects: []proofSubject{subject},
		full: make(chan struct{}), done: make(chan struct{})}
	q.last = b
	b.sealed = prev == nil || prev.repository != repository
	wait := !b.sealed
	q.mu.Unlock()
	if wait {
		select {
		case <-prev.done:
		case <-b.full:
		case <-ctx.Done():
		case <-time.After(2 * time.Second):
		}
		q.mu.Lock()
		b.sealed = true
		q.mu.Unlock()
	}
	if b.err = ctx.Err(); b.err == nil {
		b.proof, b.err = sign(ctx, repository, b.subjects)
	}
	q.mu.Lock()
	if q.last == b {
		q.last = nil
	}
	close(b.done)
	q.mu.Unlock()
	return b.proof, b.err
}
