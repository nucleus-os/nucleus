// Package layoutbench runs identical layout traces against standalone
// reference processes and the current retained Swift view implementation.
package layoutbench

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/layoutbench/reference"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const swift = "LayoutBenchmarks"
const solver = "RetainedSolve"

// shipped builds the Swift drivers as the role ships its programs, so a
// ranking describes what people run.
func shipped(build framework.Build) framework.Build {
	if build.Role == role.Linux {
		build.Configuration = framework.Deployed
	}
	return build
}

func solveBuild(build framework.Build) framework.Build {
	build.Configuration.Name = "layout-solve"
	build.Configuration.Swift = append(slices.Clone(build.Configuration.Swift), "-D", "LAYOUT_SOLVE")
	return build
}

type runner struct {
	name, producer, path string
	options              []string
}

// Tasks is opt-in. A fresh observation gets a new run label without
// invalidating any of the binaries being compared.
func Tasks(build framework.Build) []task.Task {
	var products []task.Task
	var runners []runner
	var needs []string
	for _, engine := range []string{"taffy", "starlight", "yoga"} {
		t := reference.Product(build.Role, engine)
		products = append(products, t)
		runners = append(runners, runner{engine, t.Name, engine, nil})
		if engine == "taffy" {
			runners = append(runners, runner{"taffy-unrounded", t.Name, engine, []string{"--unrounded"}})
		}
		needs = append(needs, t.Name)
	}
	bindings := reference.Bindings(build.Role)
	shaping := reference.Shaping(build.Role)
	products = append(products, bindings, shaping, replay(build, shaping.Name))
	if build.Role == role.Linux {
		products = append(products, browserTask())
	}
	build = shipped(build)
	products = append(products, build.Tasks([]string{swift})...)
	// Run the placement clock in a separate executable. Both lanes
	// rotate their own reference trials, sharing only the input products.
	split := solveBuild(build)
	products = append(products, split.Tasks([]string{swift})...)
	for _, spec := range []struct {
		lane, engine string
		build        framework.Build
	}{
		{"benchmark.layout.", "Retained", build},
		{"benchmark.layout-solve.", solver, split},
	} {
		product := spec.build.ProductTask(swift)
		selected := append(slices.Clone(runners), runner{spec.engine, product, "bin/" + swift, nil})
		inputs := append(slices.Clone(needs), shaping.Name, product)
		for _, unit := range spec.build.RuntimeLibraries([]string{swift}) {
			inputs = append(inputs, spec.build.LinkTask(unit))
		}
		products = append(products, lane(spec.lane+build.Role, spec.build, selected, inputs, shaping, bindings))
	}
	return products
}

// ViewTasks runs the same Swift driver in separate processes. Only the
// reference processes load an adapter, never the shipped UI library.
func ViewTasks(build framework.Build) []task.Task {
	build = shipped(build)
	build.Configuration.Name = "layout-views"
	build.Configuration.Swift = append(slices.Clone(build.Configuration.Swift), "-D", "LAYOUT_SUBSTITUTION")
	products := build.Tasks([]string{swift})
	product := build.ProductTask(swift)
	shaping := reference.Shaping(build.Role)
	needs := []string{product, shaping.Name}
	var runners []runner
	for _, engine := range []string{"taffy", "starlight", "yoga"} {
		adapter := reference.Adapter(build.Role, engine)
		products = append(products, adapter)
		needs = append(needs, adapter.Name)
		runners = append(runners, runner{engine, product, "bin/" + swift, []string{adapter.Name}})
		if engine == "taffy" {
			runners = append(runners, runner{"taffy-unrounded", product, "bin/" + swift, []string{adapter.Name, "--unrounded"}})
		}
	}
	runners = append(runners, runner{"Retained", product, "bin/" + swift, nil})
	for _, unit := range build.RuntimeLibraries([]string{swift}) {
		needs = append(needs, build.LinkTask(unit))
	}
	return append(products, lane("benchmark.layout-views."+build.Role, build, runners, needs, shaping, reference.Bindings(build.Role)))
}

func lane(name string, build framework.Build, runners []runner, needs []string, shaping, bindings task.Task) task.Task {
	outputs := []string{"summary", "samples", "memory"}
	compareOrder := build.Configuration.Name == "layout-views"
	if compareOrder {
		outputs = append(outputs, "adapter")
	}
	linux := build.Role == role.Linux
	tools := build.RequiredTools()
	prerequisites := append(slices.Clone(needs), bindings.Name)
	if linux {
		prerequisites = append(prerequisites, browserName)
	}
	return runTask(task.Task{
		Name: name, Role: build.Role, Configuration: build.Configuration.Name, Group: "benchmark", Measures: true,
		Recipe: identity.Module + "/internal/layoutbench", Needs: prerequisites, Tools: tools,
		Outputs: outputs,
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			inputs := identity.Inputs{Consumed: map[string]string{}}
			sources, err := identity.GitSources(ctx, env.Workspace, []string{probeSource})
			if err != nil {
				return inputs, err
			}
			inputs.Sources = sources
			inputs.Arguments = []string{os.Getenv("BITMEADOW_LAYOUT_RUN")}
			if err := framework.Consume(env, inputs.Consumed, "tree", bindings.Name); err != nil {
				return inputs, err
			}
			if linux {
				if err := framework.Consume(env, inputs.Consumed, "geometry", browserName); err != nil {
					return inputs, err
				}
			}
			return inputs, framework.Consume(env, inputs.Consumed, "tree", needs...)
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			run, err := executor(ctx, env, dir, name, build, needs, shaping.Name, true)
			if err != nil {
				return nil, err
			}
			return measure(dir, build.Role, runners, workloads(), []string{"verify", "memory", "measure"}, compareOrder, run)
		},
	})
}

func runTask(t task.Task) task.Task {
	if t.Role == role.Linux {
		return linuxroot.TestRun.Reads(t)
	}
	return t
}

func runEnvironment(ctx context.Context, build framework.Build, env *task.Env, dir string) (framework.RunEnvironment, error) {
	if build.Role == role.Linux {
		return build.TestEnvironment(ctx, env, nil, dir)
	}
	return build.RunEnvironment(ctx, env)
}

func executor(ctx context.Context, env *task.Env, dir, name string, build framework.Build, needs []string, shaping string, memory bool) (execute, error) {
	linux := build.Role == role.Linux
	chain, err := runEnvironment(ctx, build, env, dir)
	if err != nil {
		return nil, err
	}
	// Swift's relative run paths need the linked libraries on cache hits too.
	trees := map[string]string{}
	for _, need := range needs {
		tree, err := env.Tree(ctx, need)
		if err != nil {
			return nil, err
		}
		trees[need] = tree
	}
	var probe string
	if memory {
		probe, err = buildProbe(ctx, env, name, dir, chain, linux)
		if err != nil {
			return nil, err
		}
	}
	return func(id string, f fixture, r runner, mode, input, output string) error {
		command := process.Command{Path: filepath.Join(trees[r.producer], r.path), Args: append([]string{input, output, mode}, r.options...),
			Dir: dir, Env: append(slices.Clone(chain.Variables), chain.RuntimeVariables...), Isolated: chain.Isolated, Root: chain.Root}
		var libraries []string
		if build.Configuration.Name == "layout-views" && len(r.options) > 0 {
			libraries = append(libraries, filepath.Join(trees[r.options[0]], "adapter.so"))
		}
		if f.name == "shaped" {
			tree := trees[shaping]
			libraries = append(libraries, filepath.Join(tree, "shape"))
			command.Env = append(command.Env, "LAYOUT_FONT="+filepath.Join(tree, "Roboto.ttf"), "LAYOUT_LABELS="+strings.Join(labels, "\n"))
		}
		if mode == "memory" {
			libraries = append(libraries, probe)
			command.Env = append(command.Env, "LAYOUT_MEMORY_PATH="+output+".memory")
		}
		if mode == train {
			command.Env = append(command.Env, "LLVM_PROFILE_FILE="+output+".profraw")
		}
		if len(libraries) > 0 {
			loadLibraries(&command, libraries, linux)
		}
		return env.Execute(ctx, []task.Action{{Name: name + "." + id + "." + r.name, Class: task.Test, Exclusive: true, Command: command}})
	}, nil
}

const trials = 20

// Each cold result is a first observation in an independent process.
// Compare equal-size groups to bound the influence of a single launch.
func launchesPerTrial(workload string) int {
	if workload == "cold" {
		return 15
	}
	return 1
}

type result struct {
	Fixture, Engine, Operation, Metric string
	Count                              int
	P50ns, P95ns, P99ns, MaxNS         int64
	MedianOfMediansNS                  int64
	LaunchesPerTrial                   int
	Pairs, RelativePairs               int
	NoiseNS                            int64
	NoiseFraction                      *float64
}

func median(samples []int64) int64 {
	slices.Sort(samples)
	lo, hi := samples[(len(samples)-1)/2], samples[len(samples)/2]
	return lo + (hi-lo)/2
}

func summarize(workload, engine string, key series, batches [][]int64) result {
	var samples, medians []int64
	for _, batch := range batches {
		medians = append(medians, median(batch))
		samples = append(samples, batch...)
	}
	slices.Sort(samples)
	n := len(samples)
	rank := func(p int) int64 { return samples[(n*p+99)/100-1] }
	// Adjacent trials have complementary positions. Compute paired
	// changes before sorting the medians. A zero duration has no ratio.
	var deltas []int64
	var ratios []float64
	for i := 1; i < len(medians); i += 2 {
		a, b := medians[i-1], medians[i]
		deltas = append(deltas, b-a)
		if a > 0 {
			ratios = append(ratios, float64(b-a)/float64(a))
		}
	}
	res := result{Fixture: workload, Engine: engine, Operation: key.operation, Metric: key.metric,
		LaunchesPerTrial: launchesPerTrial(workload),
		Count:            n, P50ns: rank(50), P95ns: rank(95), P99ns: rank(99), MaxNS: rank(100), MedianOfMediansNS: median(medians),
		Pairs: len(deltas), RelativePairs: len(ratios)}
	if len(deltas) > 0 {
		slices.Sort(deltas)
		p95 := (len(deltas)*95+99)/100 - 1
		res.NoiseNS = max(0, deltas[p95])
		if len(ratios) == len(deltas) {
			slices.Sort(ratios)
			allowance := max(0, ratios[p95])
			res.NoiseFraction = &allowance
		}
	}
	return res
}

type execute func(id string, f fixture, r runner, mode, input, output string) error

// Rotate the first engine after each pair. Within a pair, give each
// engine complementary positions in the process launch order.
func trialOrder(runners []runner, trial int) []runner {
	offset := trial / 2 % len(runners)
	order := slices.Concat(runners[offset:], runners[:offset])
	if trial%2 == 1 {
		slices.Reverse(order)
	}
	return order
}

type series struct{ operation, metric string }
type timings map[series][][]int64

func (times timings) record(raw *bytes.Buffer, host string, f fixture, launch, order int, engine string, edits []edit, body []byte) error {
	group := launch / launchesPerTrial(f.name)
	fields := strings.Fields(string(body))
	width := 4
	if engine == solver {
		width += 2 // Post-delivery work and number of placements in this flush.
	}
	if len(fields) != len(edits)*width {
		return fmt.Errorf("%d fields for %d edits, expected %d per edit", len(fields), len(edits), width)
	}
	for j, e := range edits {
		row := fields[j*width : (j+1)*width]
		var parts [6]int64
		for k, value := range row {
			// All durations must sum without overflowing int64.
			ns, err := strconv.ParseInt(value, 10, 61)
			if err != nil || ns < 0 {
				return fmt.Errorf("invalid sample %q", value)
			}
			parts[k] = ns
		}
		build, mutation, layout, apply := parts[0], parts[1], parts[2], parts[3]
		if engine == solver {
			apply += parts[4]
			expected := int64(1)
			if e.label == "clean" || e.label == "remove" {
				expected = 0
			}
			// A second solve would charge delivery to the solve interval.
			if parts[5] != expected || (expected == 0 && apply != 0) {
				return fmt.Errorf("step %d (%s): cannot rank %d placements with %d ns delivery", j, e.label, parts[5], apply)
			}
		}
		swiftView := engine == "Retained" || strings.HasPrefix(engine, "Retained-")
		if (e.label != "mount" && build != 0) || (e.label == "remove" && (mutation != 0 || apply != 0)) || (swiftView && apply != 0) {
			return fmt.Errorf("unexpected timing phases at step %d (%s): %v", j, e.label, parts)
		}
		add := func(metric string, ns int64) {
			fmt.Fprintf(raw, "%s,%s,%d,%d,%s,%d,%s,%t,%s,%d\n", host, f.name, launch, order, engine, j, e.label, e.warmup, metric, ns)
			if e.warmup {
				return
			}
			key := series{e.label, metric}
			if len(times[key]) == group {
				times[key] = append(times[key], nil)
			}
			times[key][group] = append(times[key][group], ns)
		}
		if engine != solver {
			add("native", build+mutation+layout+apply)
		}
		if e.label == "remove" {
			continue
		}
		if e.label == "mount" {
			add("construct", build)
		}
		add("mutation", mutation)
		add("layout", layout)
		if e.label == "size-only" || e.label == "size-repeat" {
			add("query", mutation+layout)
		} else if swiftView {
			add("arrange", mutation+layout)
		} else {
			add("solve", mutation+layout)
			add("apply", apply)
			if engine == solver {
				add("delivery", parts[3])
				add("afterDelivery", parts[4])
			}
		}
	}
	return nil
}

func participants(f fixture, all []runner) []runner {
	if f.nodes[0].kind != grid {
		return all
	}
	// NitroLayout exposes no grid API at the pinned revision.
	var selected []runner
	for _, r := range all {
		if r.name == "starlight" || r.name == "yoga" {
			continue
		}
		selected = append(selected, r)
	}
	return selected
}

func measure(dir, host string, all []runner, fixtures []fixture, modes []string, compareOrder bool, run execute) (map[string]string, error) {
	var results []result
	var raw, memory, adapter bytes.Buffer
	fmt.Fprintln(&adapter, "host,fixture,engine,step,operation,syncNS,solveReadbackNS,diffNS")
	fmt.Fprintln(&memory, "host,fixture,engine,step,operation,warmup,allocations,measurements,heapBytes,heapDeltaBytes,peakRSSBytes")
	fmt.Fprintln(&raw, "host,fixture,launch,order,engine,step,operation,warmup,metric,ns")
	input, output := filepath.Join(dir, "input"), filepath.Join(dir, "output")
	for _, mode := range modes {
		for _, f := range fixtures {
			runners := participants(f, all)
			launches := launchesPerTrial(f.name)
			count, skip, repeats := 1, 0, 2
			if mode == "measure" {
				count = trials * launches
			}
			if mode != "verify" {
				skip, repeats = 6, 24
				if len(f.initial) > 0 {
					skip, repeats = 8, 128
				}
			}
			edits := f.trace(skip, repeats)
			var data bytes.Buffer
			if err := f.write(&data, edits); err != nil {
				return nil, err
			}
			if err := os.WriteFile(input, data.Bytes(), 0644); err != nil {
				return nil, err
			}
			times := map[string]timings{}
			var deliveryOrder []byte
			for launch := range count {
				// Give corresponding launches in each pair complementary
				// positions, rotating the first engine within a cold group.
				group, within := launch/launches, launch%launches
				for i, r := range trialOrder(runners, group+2*within) {
					id := fmt.Sprintf("%s.%s.%d", f.name, mode, launch)
					if err := run(id, f, r, mode, input, output); err != nil {
						return nil, err
					}
					path := output
					if mode == "memory" {
						path += ".memory"
					}
					body, err := os.ReadFile(path)
					if err != nil {
						return nil, err
					}
					if err := os.Remove(path); err != nil {
						return nil, err
					}
					if mode == "memory" {
						if err := recordMemory(&memory, host, f, r.name, edits, body); err != nil {
							return nil, fmt.Errorf("%s %s: %w", id, r.name, err)
						}
						continue
					}
					if mode == "verify" {
						if compareOrder {
							order, err := os.ReadFile(output + ".order")
							if err != nil {
								return nil, err
							}
							if deliveryOrder != nil && !bytes.Equal(deliveryOrder, order) {
								offset := 0
								for offset < min(len(order), len(deliveryOrder)) && order[offset] == deliveryOrder[offset] {
									offset++
								}
								return nil, fmt.Errorf("%s %s: delivered views or order differ at byte %d", id, r.name, offset)
							}
							deliveryOrder = order
							if err := os.Remove(output + ".order"); err != nil {
								return nil, err
							}
							if r.name != "Retained" {
								data, err := os.ReadFile(output + ".adapter")
								if err != nil {
									return nil, err
								}
								rows := strings.Fields(string(data))
								if len(rows) != len(edits) {
									return nil, fmt.Errorf("%s %s: got %d adapter steps, want %d", id, r.name, len(rows), len(edits))
								}
								for j, row := range rows {
									fmt.Fprintf(&adapter, "%s,%s,%s,%d,%s,%s\n", host, f.name, r.name, j, edits[j].label, row)
								}
								if err := os.Remove(output + ".adapter"); err != nil {
									return nil, err
								}
							}
						}
						if err := f.verify(bytes.NewReader(body), edits); err != nil {
							return nil, fmt.Errorf("%s %s: %w", f.name, r.name, err)
						}
						continue
					}
					if times[r.name] == nil {
						times[r.name] = timings{}
					}
					if err := times[r.name].record(&raw, host, f, launch, i, r.name, edits, body); err != nil {
						return nil, fmt.Errorf("%s %s: %w", id, r.name, err)
					}
				}
			}
			for _, r := range runners {
				for key, batches := range times[r.name] {
					results = append(results, summarize(f.name, r.name, key, batches))
				}
			}
		}
	}
	slices.SortFunc(results, func(a, b result) int {
		return slices.Compare([]string{a.Fixture, a.Engine, a.Operation, a.Metric}, []string{b.Fixture, b.Engine, b.Operation, b.Metric})
	})
	summary, err := json.MarshalIndent(results, "", "  ")
	if err != nil {
		return nil, err
	}
	files := map[string]string{"summary": filepath.Join(dir, "summary.json"), "samples": filepath.Join(dir, "samples.csv")}
	files["memory"] = filepath.Join(dir, "memory.csv")
	if compareOrder {
		files["adapter"] = filepath.Join(dir, "adapter.csv")
		if err := os.WriteFile(files["adapter"], adapter.Bytes(), 0644); err != nil {
			return nil, err
		}
	}
	if err := os.WriteFile(files["memory"], memory.Bytes(), 0644); err != nil {
		return nil, err
	}
	if err := os.WriteFile(files["samples"], raw.Bytes(), 0644); err != nil {
		return nil, err
	}
	return files, os.WriteFile(files["summary"], summary, 0644)
}
