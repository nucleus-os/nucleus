// Package admission orders ready work within a bounded resource.
package admission

import (
	"context"
	"fmt"
	"slices"
	"sync"
)

// Queue owns its limits under one lock. Work waiting for the heavy slot
// cannot occupy a CPU slot and delay an independent compile.
type Queue struct {
	mu          sync.Mutex
	limit, free Resources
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

// Resources are a reservation for the lifetime of an action, in MiB.
// CPU slots and the heavy-action limit are accounted for separately.
type Resources struct {
	Memory, Scratch int64
}

func (r Resources) fits(limit Resources) bool {
	return r.Memory <= limit.Memory && r.Scratch <= limit.Scratch
}

type request struct {
	cost     Resources
	priority int
	share    Share
	ready    chan struct{}
}

// New creates a queue with capacity slots. At most maxBypasses
// consecutive grants can pass the oldest eligible request.
func New(capacity, maxBypasses int, limit Resources) *Queue {
	if capacity < 1 || maxBypasses < 0 || limit.Memory < 0 || limit.Scratch < 0 {
		panic("invalid admission limits")
	}
	return &Queue{limit: limit, free: limit, capacity: capacity, available: capacity, maxBypasses: maxBypasses}
}

// Acquire returns the release function for the request's slots, or the
// cancellation error without holding any capacity.
func (a *Queue) Acquire(ctx context.Context, share Share, priority int, cost Resources) (func(), error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if cost.Memory < 0 || cost.Scratch < 0 || !cost.fits(a.limit) {
		return nil, fmt.Errorf("action needs %d MiB memory and %d MiB scratch, budget is %d and %d MiB", cost.Memory, cost.Scratch, a.limit.Memory, a.limit.Scratch)
	}
	r := &request{cost: cost, priority: priority, share: share, ready: make(chan struct{})}
	a.mu.Lock()
	a.waiting = append(a.waiting, r)
	a.dispatch()
	a.mu.Unlock()
	release := func() {
		a.mu.Lock()
		a.free.Memory += cost.Memory
		a.free.Scratch += cost.Scratch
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
				a.grant(r)
			}
			return
		}
		first, best := -1, -1
		for i, r := range a.waiting {
			if !r.cost.fits(a.free) || r.share == Heavy && a.heavy {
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
		a.grant(r)
	}
}

func (a *Queue) grant(r *request) {
	a.free.Memory -= r.cost.Memory
	a.free.Scratch -= r.cost.Scratch
	close(r.ready)
}
