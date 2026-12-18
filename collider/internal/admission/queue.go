// Package admission orders ready work within a bounded resource.
package admission

import (
	"context"
	"slices"
	"sync"
)

// Queue owns its limits under one lock. Work waiting for the heavy slot
// cannot occupy a CPU slot and delay an independent compile.
type Queue struct {
	mu          sync.Mutex
	capacity    int
	available   int
	heavy       bool
	waiting     []*request
	prioritized int
	maxBypasses int
}

// Share says what a request's work may run beside.
type Share int

const (
	// Shared work runs beside any other.
	Shared Share = iota
	// Heavy work fills the machine by itself, as a build that starts its
	// own compilers does. It runs beside shared work and beside no other
	// heavy work.
	Heavy
	// Alone work runs beside no other, as a measurement does. Once it
	// waits the queue grants nothing else, so the slots drain, and it
	// holds every slot until it returns them.
	Alone
)

type request struct {
	priority int
	share    Share
	ready    chan struct{}
}

// New creates a queue with capacity slots. At most maxBypasses
// consecutive grants can pass the oldest eligible request.
func New(capacity, maxBypasses int) *Queue {
	if capacity < 1 || maxBypasses < 0 {
		panic("invalid admission limits")
	}
	return &Queue{capacity: capacity, available: capacity, maxBypasses: maxBypasses}
}

// Acquire returns the release function for the request's slots, or the
// cancellation error without holding any capacity.
func (a *Queue) Acquire(ctx context.Context, share Share, priority int) (func(), error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	r := &request{priority: priority, share: share, ready: make(chan struct{})}
	a.mu.Lock()
	a.waiting = append(a.waiting, r)
	a.dispatch()
	a.mu.Unlock()
	release := func() {
		a.mu.Lock()
		switch share {
		case Alone:
			a.available = a.capacity
		case Heavy:
			a.heavy = false
			a.available++
		default:
			a.available++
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
			// A request to run alone held back every grant behind it.
			a.dispatch()
		}
		a.mu.Unlock()
		// The grant can race cancellation. Return the reserved slot.
		if i < 0 {
			release()
		}
		return nil, ctx.Err()
	}
}

// Prefer the longest downstream chain, FIFO on ties. Work that runs alone
// comes before all of it, in arrival order, once every slot is free.
func (a *Queue) dispatch() {
	for a.available > 0 && len(a.waiting) > 0 {
		if alone := slices.IndexFunc(a.waiting, func(r *request) bool { return r.share == Alone }); alone >= 0 {
			if a.available == a.capacity {
				r := a.waiting[alone]
				a.waiting = slices.Delete(a.waiting, alone, alone+1)
				a.available = 0
				close(r.ready)
			}
			return
		}
		first, best := -1, -1
		for i, r := range a.waiting {
			if r.share == Heavy && a.heavy {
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
		if r.share == Heavy {
			a.heavy = true
		}
		close(r.ready)
	}
}
