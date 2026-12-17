package plan

import (
	"context"
	"os"
	"strings"
	"sync"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/trace"
)

// EnvironmentSection is the account cache section holding the extracted
// environment trees: the tools, headers and libraries a Linux action's root
// is layered from. Each is named by its digest and read by every checkout.
const EnvironmentSection = "environments"

// environmentTree is one environment tree the command leased.
type environmentTree struct {
	once  sync.Once
	path  string
	err   error
	lease cache.Lease
}

// environmentFor leases the account's extraction of a producer's "tree"
// output, extracting it first when the account has none, as consumer's
// work. An action mounts the tree at a path of its own, so the extraction
// belongs to no checkout. The command keeps the lease until it closes:
// reclamation never takes a tree a running action has mounted.
func (p *planner) environmentFor(ctx context.Context, consumer, producer string) (string, error) {
	digest, err := p.digest(producer, "tree")
	if err != nil {
		return "", err
	}
	p.mu.Lock()
	tree, ok := p.environments[digest]
	if !ok {
		tree = new(environmentTree)
		p.environments[digest] = tree
	}
	p.mu.Unlock()
	tree.once.Do(func() {
		store, err := cache.Open(EnvironmentSection)
		if err != nil {
			tree.err = err
			return
		}
		tree.lease, tree.err = store.Use(ctx, strings.TrimPrefix(digest, "sha256:"),
			// The store installs an entry whole or not at all, and a tree
			// mounted at a path of its own need hold no usr.
			func(entry string) bool {
				info, err := os.Stat(entry)
				return err == nil && info.IsDir()
			},
			func(staging string) error {
				fetched, err := p.fetchFor(ctx, consumer, producer, "tree")
				if err != nil {
					return err
				}
				extracting := p.begin(producer, trace.SpanExtract, trace.Event{For: consumer})
				err = archive.Extract(fetched, staging)
				elapsed := extracting.end(ctx, err, trace.Event{})
				p.mu.Lock()
				if result := p.results[producer]; result != nil {
					result.Timing.ExtractSeconds += elapsed
				}
				p.mu.Unlock()
				return err
			})
		if tree.err == nil {
			tree.path = tree.lease.Path
		}
	})
	return tree.path, tree.err
}
