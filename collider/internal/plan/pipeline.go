package plan

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"sync"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

// A task can hand some outputs on before its run ends, and a consumer that
// reads nothing else of it starts then. What the consumer makes stays
// provisional until the task has ended: only then is it kept, shared,
// published or given to a task that needs all of it. When the task fails,
// the consumer's work stops and is discarded, and it is blocked as if it
// had never started.

// errUnconfirmed ends the work of a task whose early input's producer failed.
var errUnconfirmed = errors.New("a task whose early outputs it read has failed")

// pipeline finds the needs of t it can start on early. A task another job
// produces reads published products, which are never early.
func (p *planner) pipeline(t task.Task, producers map[string]task.Task) {
	if p.awaited(t) {
		return
	}
	for _, need := range t.Needs {
		reads := t.Reads[need]
		if len(reads) > 0 && !slices.ContainsFunc(reads, func(slot string) bool {
			return !slices.Contains(producers[need].Early, slot)
		}) {
			p.following[t.Name] = append(p.following[t.Name], need)
		}
	}
}

// declares refuses a read t does not declare of a producer whose reads it
// does. t may start on that producer's early outputs, so it can read no
// other, whether or not the producer happens to have ended.
func declares(t task.Task, producer, slot string) error {
	if reads := t.Reads[producer]; len(reads) > 0 && !slices.Contains(reads, slot) {
		return fmt.Errorf("%s reads %s of %s, which it does not declare", t.Name, slot, producer)
	}
	return nil
}

// release lets the consumers of a task's early outputs start.
func (p *planner) release(name string) {
	if early := p.early[name]; early != nil {
		early.once.Do(func() {
			p.trace().Emit(trace.Event{Kind: trace.KindOffer, Task: name})
			close(early.opened)
		})
	}
}

// opening is closed once, when a task's early outputs are usable.
type opening struct {
	once   sync.Once
	opened chan struct{}
}

// hasEnded reports whether every output of a task is settled.
func (p *planner) hasEnded(name string) bool {
	select {
	case <-p.ready[name]:
		return true
	default:
		return false
	}
}

// failed reports whether a task that has ended left its consumers nothing.
func (p *planner) failed(name string) bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	result := p.results[name]
	// A task that only failed to reproduce still has its product.
	return (result.State == StateFailed || result.State == StateBlocked ||
		result.State == StateCancelled || result.State == StateUnstarted) && len(result.Diverged) == 0
}

// offer is a running task's Env.Offer. A repeated task hands on only what
// the stored product holds: when it differs, or is not known yet, the
// consumers wait for the outputs the comparison leaves them.
func (p *planner) offer(t task.Task, directory string, stored *product.VerifiedProduct) func(map[string]string) error {
	return func(outputs map[string]string) error {
		if p.repeats(t) && stored == nil {
			return nil
		}
		sums, paths := map[string]string{}, map[string]string{}
		for slot, path := range outputs {
			if !slices.Contains(t.Early, slot) {
				return fmt.Errorf("%s hands on %s, which it does not declare early", t.Name, slot)
			}
			sum, err := fileDigest(path)
			if err != nil {
				return err
			}
			if stored != nil && stored.Outputs[slot].Digest != sum {
				return nil
			}
			sums[slot] = sum.String()
		}
		for _, slot := range t.Early {
			if sums[slot] == "" {
				return fmt.Errorf("%s hands on its early outputs without %s", t.Name, slot)
			}
			paths[slot] = filepath.Join(p.kept, t.Name, slot)
			if err := take(directory, outputs[slot], paths[slot]); err != nil {
				return fmt.Errorf("keep output %s: %w", slot, err)
			}
		}
		p.mu.Lock()
		if p.offered[t.Name] != nil {
			p.mu.Unlock()
			return fmt.Errorf("%s hands its early outputs on twice", t.Name)
		}
		p.offered[t.Name], p.local[t.Name] = sums, paths
		p.mu.Unlock()
		p.release(t.Name)
		return nil
	}
}

// watch is the context of t's run, which ends when a task t started on early
// fails: nothing t would go on to make could be kept.
func (p *planner) watch(ctx context.Context, t task.Task) (context.Context, func()) {
	running, stop := context.WithCancelCause(ctx)
	for _, need := range p.following[t.Name] {
		go func() {
			select {
			case <-running.Done():
			case <-p.ready[need]:
				if p.failed(need) {
					stop(errUnconfirmed)
				}
			}
		}()
	}
	return running, func() { stop(nil) }
}

// confirm waits until every task t started on early has ended, and returns
// those that failed. Nothing t made is kept before that, and a wait that ctx
// ends has confirmed nothing.
func (p *planner) confirm(ctx context.Context, t task.Task) (blocked []string, err error) {
	following := p.following[t.Name]
	if !slices.ContainsFunc(following, func(need string) bool { return !p.hasEnded(need) || p.failed(need) }) {
		return nil, nil
	}
	waiting := p.begin(t.Name, trace.SpanConfirm, trace.Event{})
	defer func() { waiting.end(ctx, err, trace.Event{}) }()
	for _, need := range following {
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-p.ready[need]:
		}
		if p.failed(need) {
			blocked = append(blocked, need)
		}
	}
	return blocked, nil
}
