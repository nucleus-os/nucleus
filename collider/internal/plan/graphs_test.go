package plan

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"math/rand/v2"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"testing"
	"testing/synctest"
	"time"

	digest "github.com/opencontainers/go-digest"
	"oras.land/oras-go/v2/content/memory"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// A drawnTask is one task of a drawn graph. Its output holds its name, its
// variant and the outputs it consumes, so a changed variant changes every
// output downstream.
type drawnTask struct {
	needs   []int
	variant int
	// breaks fails its execution, and unproven the proof of its product.
	breaks, unproven bool
	takes, proves    time.Duration
}

type drawnGraph struct {
	prefix string
	tasks  []drawnTask
}

func drawGraph(random *rand.Rand, prefix string) drawnGraph {
	graph := drawnGraph{prefix: prefix, tasks: make([]drawnTask, 2+random.IntN(11))}
	density := random.Float64()
	for i := range graph.tasks {
		drawn := &graph.tasks[i]
		for need := range i {
			if random.Float64() < density/2 {
				drawn.needs = append(drawn.needs, need)
			}
		}
		drawn.breaks, drawn.unproven = random.IntN(8) == 0, random.IntN(8) == 0
		drawn.takes = time.Duration(random.IntN(4)) * time.Second
		drawn.proves = time.Duration(random.IntN(4)) * time.Second
	}
	return graph
}

func (graph drawnGraph) name(i int) string { return fmt.Sprintf("%s.%d", graph.prefix, i) }

// closure marks each task that is marked by itself or by a task it reaches
// through its needs.
func (graph drawnGraph) closure(own func(drawnTask, int) bool) []bool {
	marked := make([]bool, len(graph.tasks))
	for i, drawn := range graph.tasks {
		marked[i] = own(drawn, i) || slices.ContainsFunc(drawn.needs, func(need int) bool { return marked[need] })
	}
	return marked
}

// catalog lists the graph's tasks in a random order that keeps producers
// first, and counts each execution.
func (graph drawnGraph) catalog(random *rand.Rand, executed func(int)) ([]task.Task, map[string]bool) {
	var catalog []task.Task
	selected := map[string]bool{}
	for len(catalog) < len(graph.tasks) {
		i := random.IntN(len(graph.tasks))
		drawn := graph.tasks[i]
		if selected[graph.name(i)] || slices.ContainsFunc(drawn.needs, func(need int) bool { return !selected[graph.name(need)] }) {
			continue
		}
		var needs []string
		for _, need := range drawn.needs {
			needs = append(needs, graph.name(need))
		}
		selected[graph.name(i)] = true
		catalog = append(catalog, task.Task{
			Name: graph.name(i), Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"}, Needs: needs,
			Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
				inputs := identity.Inputs{Arguments: []string{fmt.Sprint(drawn.variant)}, Consumed: map[string]string{}}
				for _, need := range needs {
					sum, err := env.Digest(need, "out")
					if err != nil {
						return inputs, err
					}
					inputs.Consumed[need] = sum
				}
				return inputs, nil
			},
			Run: func(_ context.Context, env *task.Env, directory string) (map[string]string, error) {
				executed(i)
				time.Sleep(drawn.takes)
				if drawn.breaks {
					return nil, errors.New("broke")
				}
				content := fmt.Sprintln(graph.name(i), drawn.variant)
				for _, need := range needs {
					sum, err := env.Digest(need, "out")
					if err != nil {
						return nil, err
					}
					content += sum + "\n"
				}
				path := filepath.Join(directory, "out")
				return map[string]string{"out": path}, os.WriteFile(path, []byte(content), 0644)
			},
		})
	}
	return catalog, selected
}

// Drawn graphs with drawn durations and failures resolve as a few rules
// say, in whatever order their tasks finish: a failure stops exactly what
// depends on it, a change repeats exactly what it reaches, keys follow the
// graph alone, and nothing is published before what it was built from.
func TestDrawnGraphsResolveByTheirDependencies(t *testing.T) {
	root, baseline := planWorkspace(t)
	for seed := range uint64(60) {
		t.Run(fmt.Sprint(seed), func(t *testing.T) {
			random := rand.New(rand.NewPCG(seed, 0))
			graph := drawGraph(random, fmt.Sprintf("seed%d", seed))
			// resolve returns each task's result and how often it executed.
			resolve := func(options Options, prepare func(*planner)) (map[string]*Result, []int) {
				var mu sync.Mutex
				executions := make([]int, len(graph.tasks))
				catalog, selected := graph.catalog(random, func(i int) {
					mu.Lock()
					executions[i]++
					mu.Unlock()
				})
				p := testPlanner(t, root, baseline, role.Linux, options)
				prepare(p)
				admitOutsideBubble(t, p)
				synctest.Test(t, func(t *testing.T) {
					// The results judge each failure.
					_ = p.resolveAll(t.Context(), catalog, selected)
				})
				// The seeds share the checkout, which this command holds
				// until it ends.
				endCommand(p)
				return p.results, executions
			}
			broken := graph.closure(func(drawn drawnTask, _ int) bool { return drawn.breaks })
			// reusable marks the tasks that executed before and have not
			// changed since, by what they do themselves or consume.
			local := func(reusable func(int) bool) map[string]*Result {
				t.Helper()
				results, executions := resolve(Options{}, func(*planner) {})
				for i, drawn := range graph.tasks {
					var blocked []string
					for _, need := range drawn.needs {
						if broken[need] {
							blocked = append(blocked, graph.name(need))
						}
					}
					state, times := StateExecuted, 1
					switch {
					case len(blocked) > 0:
						state, times = StateBlocked, 0
					case drawn.breaks:
						state = StateFailed
					case reusable(i):
						state, times = StateCached, 0
					}
					got := results[graph.name(i)]
					if got.State != state || executions[i] != times || !slices.Equal(got.Blocked, blocked) {
						t.Errorf("task %d is %s by %v after %d executions, want %s by %v after %d",
							i, got.State, got.Blocked, executions[i], state, blocked, times)
					}
				}
				return results
			}
			first := local(func(int) bool { return false })
			again := local(func(int) bool { return true })

			store := memory.New()
			published, _ := resolve(Options{Publish: true}, func(p *planner) {
				tasks := map[string]int{}
				for i := range graph.tasks {
					tasks[graph.name(i)] = i
				}
				p.publisher = testPublisher(store, func(ctx context.Context, key string, _ digest.Digest) error {
					p.mu.Lock()
					keys := map[string]string{}
					for name, result := range p.results {
						keys[name] = result.Key
					}
					p.mu.Unlock()
					for name, held := range keys {
						if held != key {
							continue
						}
						drawn := graph.tasks[tasks[name]]
						for _, need := range drawn.needs {
							if _, err := store.Resolve(ctx, "sha256-"+keys[graph.name(need)]); err != nil {
								t.Errorf("%s is proven before its input %s is public", name, graph.name(need))
							}
						}
						time.Sleep(drawn.proves)
						if drawn.unproven {
							return errors.New("no proof")
						}
					}
					return nil
				})
			})
			withheld := graph.closure(func(drawn drawnTask, _ int) bool { return drawn.breaks || drawn.unproven })
			for i, drawn := range graph.tasks {
				name := graph.name(i)
				for run, results := range map[string]map[string]*Result{"again": again, "to publish": published} {
					if key := results[name].Key; key != "" && first[name].Key != "" && key != first[name].Key {
						t.Errorf("task %d has key %s first and %s %s", i, first[name].Key, key, run)
					}
				}
				_, err := store.Resolve(t.Context(), "sha256-"+first[name].Key)
				if public := first[name].Key != "" && err == nil; public == withheld[i] {
					t.Errorf("task %d is public: %t, want %t", i, public, !withheld[i])
				}
				state := published[name].State
				inputsWithheld := slices.ContainsFunc(drawn.needs, func(need int) bool { return withheld[need] })
				switch {
				case !withheld[i] && state != StateExecuted,
					withheld[i] && !inputsWithheld && state != StateFailed,
					// It can fail itself before it learns of its input.
					inputsWithheld && state != StateBlocked && !(drawn.breaks && state == StateFailed):
					t.Errorf("task %d is %s after publishing: withheld %t, its inputs %t", i, state, withheld[i], inputsWithheld)
				}
			}

			changed := random.IntN(len(graph.tasks))
			graph.tasks[changed].variant++
			reached := graph.closure(func(_ drawnTask, i int) bool { return i == changed })
			after := local(func(i int) bool { return !reached[i] })
			for i := range graph.tasks {
				name := graph.name(i)
				if before, now := first[name].Key, after[name].Key; before != "" && (before != now) != reached[i] {
					t.Errorf("task %d went from key %s to %s after task %d changed", i, before, now, changed)
				}
			}
			if t.Failed() {
				t.Logf("graph %+v", graph.tasks)
				t.Logf("states %v", slices.Collect(maps.Keys(first)))
			}
		})
	}
}
