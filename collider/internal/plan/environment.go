package plan

import (
	"context"
	"fmt"
	"sync"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/environment"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

// pinnedEnvironment is the checkout's environment, read once when a task
// first asks for a tree.
type pinnedEnvironment struct {
	once     sync.Once
	checkout *environment.Checkout
	err      error
}

func (p *planner) pinnedEnvironment() (*environment.Checkout, error) {
	p.pinned.once.Do(func() {
		p.pinned.checkout, p.pinned.err = environment.Open(p.Workspace)
	})
	return p.pinned.checkout, p.pinned.err
}

// declared returns the digest the checkout declares of an environment
// tree, which a task that reads the tree keys on. No task produces a tree
// and no store holds one: the lock names its bytes, so a host that cannot
// assemble it derives the same key as one that can.
func (p *planner) declared(tree string) (string, error) {
	checkout, err := p.pinnedEnvironment()
	if err != nil {
		return "", err
	}
	return checkout.Digest(tree)
}

// environmentTree is one environment tree the command leased.
type environmentTree struct {
	once  sync.Once
	path  string
	err   error
	lease cache.Lease
}

// environmentFor leases the account's copy of an environment tree,
// assembling it first from the checkout's pins when the account holds
// none, as consumer's work. An action mounts the tree at a path of its own,
// so the copy belongs to no checkout. The command keeps the lease until it
// closes: reclamation never takes a tree a running action has mounted.
func (p *planner) environmentFor(ctx context.Context, consumer, tree string) (string, error) {
	checkout, err := p.pinnedEnvironment()
	if err != nil {
		return "", err
	}
	p.mu.Lock()
	held, ok := p.environments[tree]
	if !ok {
		held = new(environmentTree)
		p.environments[tree] = held
	}
	p.mu.Unlock()
	held.once.Do(func() {
		held.lease, held.err = checkout.Provision(ctx, tree, func() func(error) {
			// An assembly acquires what the account has not kept, which
			// for a toolchain is long enough to say so.
			fmt.Fprintf(p.Log, "%-30s assembling from its pins\n", tree)
			assembling := p.begin(tree, trace.SpanAssemble, trace.Event{For: consumer})
			return func(err error) { assembling.end(ctx, err, trace.Event{}) }
		})
		if held.err == nil {
			held.path = held.lease.Path
		}
	})
	return held.path, held.err
}
