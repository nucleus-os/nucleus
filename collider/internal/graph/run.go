package graph

import (
	"context"
	"errors"
	"fmt"
)

type Result struct {
	Name      string
	Err       error
	BlockedBy []string
	Cancelled bool
}

// Run schedules a validated graph. report runs serially on the scheduler.
func (graph *Graph) Run(ctx context.Context, limit int, execute func(context.Context, Task) error, report func(Result)) error {
	if limit < 1 {
		return fmt.Errorf("task concurrency must be positive")
	}
	results := make(map[string]Result, len(graph.order))
	running := make(map[string]bool)
	scratchOwners := make(map[string]bool)
	finished := make(chan Result, limit)
	var failures []error
	exclusive := false
	cancellation := ctx.Done()

	record := func(result Result) {
		results[result.Name] = result
		if result.Err != nil {
			failures = append(failures, fmt.Errorf("%s: %w", result.Name, result.Err))
		}
		report(result)
	}

	for len(results) < len(graph.order) {
		for _, name := range graph.order {
			if _, done := results[name]; done || running[name] {
				continue
			}
			if ctx.Err() != nil {
				record(Result{Name: name, Cancelled: true})
				continue
			}
			task := graph.tasks[name]
			var blocked []string
			ready := true
			for _, dependency := range task.Dependencies {
				result, done := results[dependency]
				ready = ready && done
				if result.Err != nil || len(result.BlockedBy) > 0 || result.Cancelled {
					blocked = append(blocked, dependency)
				}
			}
			if !ready {
				continue
			}
			if len(blocked) > 0 {
				record(Result{Name: name, BlockedBy: blocked})
				continue
			}
			if exclusive || len(running) == limit || scratchOwners[task.Scratch] {
				continue
			}
			if task.Exclusive && len(running) > 0 {
				break
			}
			exclusive = task.Exclusive
			running[name] = true
			if task.Scratch != "" {
				scratchOwners[task.Scratch] = true
			}
			go func(task Task) {
				err := execute(ctx, task)
				finished <- Result{Name: task.Name, Err: err, Cancelled: ctx.Err() != nil}
			}(task)
		}
		if len(running) == 0 {
			continue
		}
		select {
		case result := <-finished:
			task := graph.tasks[result.Name]
			delete(running, result.Name)
			delete(scratchOwners, task.Scratch)
			exclusive = false
			record(result)
		case <-cancellation:
			cancellation = nil
		}
	}
	return errors.Join(append(failures, ctx.Err())...)
}
