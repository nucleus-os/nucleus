package plan

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"slices"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/explain"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

// Assume supplies the digest of a producer's output before anything built
// it, given the producer's key.
type Assume func(producer, key, slot string) string

// EveryOutputFollowsItsKey assumes an output changes exactly when its
// producer's key does: the widest a change can reach, since a producer
// whose key changed may still write the bytes it wrote before.
func EveryOutputFollowsItsKey(producer, key, slot string) string {
	sum := sha256.Sum256([]byte(producer + "\x00" + key + "\x00" + slot))
	return "sha256:" + hex.EncodeToString(sum[:])
}

// Keys derives the key of every task of catalog, in its order, as a host
// that matches its declared role does, and without a store: assume stands in
// for each consumed output. It answers which keys a change to the checkout
// or the declarations can reach, before anything is built.
func Keys(ctx context.Context, workspace string, catalog []task.Task, assume Assume) (explain.Set, error) {
	baseline, err := role.Load(workspace)
	if err != nil {
		return nil, err
	}
	ctx = identity.WithSnapshot(ctx)
	p := newPlanner(Options{Workspace: workspace, DryRun: true, Log: io.Discard}, "", baseline, "")
	derived := make(explain.Set, len(catalog))
	unbuilt := func(what string) error {
		return fmt.Errorf("a key reads only digests, and this one reads %s", what)
	}
	for _, t := range catalog {
		if _, ok := derived[t.Name]; ok {
			return nil, fmt.Errorf("the catalog declares %s twice", t.Name)
		}
		var reads []trace.Read
		env := &task.Env{
			Workspace: workspace, Baseline: baseline, Log: io.Discard,
			Digest: func(producer, slot string) (string, error) {
				record, ok := derived[producer]
				if !ok {
					return "", fmt.Errorf("%s reads %s, which the catalog does not declare before it", t.Name, producer)
				}
				if !slices.Contains(t.Needs, producer) {
					return "", fmt.Errorf("%s reads %s without needing it", t.Name, producer)
				}
				if err := declares(t, producer, slot); err != nil {
					return "", err
				}
				read := trace.Read{Producer: producer, Slot: slot, Digest: assume(producer, record.Key, slot)}
				if !slices.Contains(reads, read) {
					reads = append(reads, read)
				}
				return read.Digest, nil
			},
			Fetch: func(_ context.Context, producer, slot string) (string, error) {
				return "", unbuilt(producer + "'s " + slot)
			},
			Tree: func(_ context.Context, producer string) (string, error) {
				return "", unbuilt(producer + "'s tree")
			},
			Declared: p.declared,
			Environment: func(_ context.Context, tree string) (string, error) {
				return "", unbuilt("the tree " + tree)
			},
			Execute: func(context.Context, []task.Action) error { return errors.New("a key executes nothing") },
		}
		inputs, err := p.inputs(ctx, t, env)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", t.Name, err)
		}
		key, canonical, err := inputs.Key()
		if err != nil {
			return nil, fmt.Errorf("%s: %w", t.Name, err)
		}
		derived[t.Name] = explain.Record{Task: t.Name, Key: key, Inputs: canonical, Reads: reads}
	}
	return derived, nil
}
