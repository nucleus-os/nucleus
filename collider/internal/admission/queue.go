// Package admission orders ready work within a bounded resource.
package admission

import (
	"context"
	"slices"
	"sync"
)

// Queue owns both limits under the same lock. Work waiting for the
// heavy slot cannot occupy a CPU slot and delay an independent compile.
type Queue struct {
	mu          sync.Mutex
	available   int
	heavy       bool
	waiting     []*request
	prioritized int
	maxBypasses int
}

type request struct {
	priority int
	heavy    bool
	ready    chan struct{}
}

// New creates a queue with capacity slots. At most one heavy request
// may hold a slot at a time. At most maxBypasses consecutive grants
// can pass the oldest eligible request.
func New(capacity, maxBypasses int) *Queue {
	if capacity < 1 || maxBypasses < 0 {
		panic("invalid admission limits")
	}
	return &Queue{available: capacity, maxBypasses: maxBypasses}
}

// Acquire returns the release function for one slot, or the cancellation
// error without holding any capacity.
func (a *Queue) Acquire(ctx context.Context, heavy bool, priority int) (func(), error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	r := &request{priority: priority, heavy: heavy, ready: make(chan struct{})}
	a.mu.Lock()
	a.waiting = append(a.waiting, r)
	a.dispatch()
	a.mu.Unlock()
	release := func() {
		a.mu.Lock()
		a.available++
		if heavy {
			a.heavy = false
		}
		a.dispatch()
		a.mu.Unlock()
	}
	select {
	case <-r.ready:
		if err := ctx.Err(); err != nil {
			release()
			return nil, err
		}
		return release, nil
	case <-ctx.Done():
		a.mu.Lock()
		i := slices.Index(a.waiting, r)
		if i >= 0 {
			a.waiting = slices.Delete(a.waiting, i, i+1)
		}
		a.mu.Unlock()
		// The grant can race cancellation. Return the reserved slot.
		if i < 0 {
			release()
		}
		return nil, ctx.Err()
	}
}

// Prefer the longest downstream chain, FIFO on ties.
func (a *Queue) dispatch() {
	for a.available > 0 && len(a.waiting) > 0 {
		first, best := -1, -1
		for i, r := range a.waiting {
			if r.heavy && a.heavy {
				continue
			}
			if first == -1 {
				first = i
			}
			if best == -1 || r.priority > a.waiting[best].priority {
				best = i
			}
		}
		if first < 0 {
			return
		}
		if a.prioritized >= a.maxBypasses {
			best = first
		}
		if first == best {
			a.prioritized = 0
		} else {
			a.prioritized++
		}
		r := a.waiting[best]
		a.waiting = slices.Delete(a.waiting, best, best+1)
		a.available--
		if r.heavy {
			a.heavy = true
		}
		close(r.ready)
	}
}
