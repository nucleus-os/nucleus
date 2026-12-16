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

	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/layoutbench/reference"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const swift = "LayoutBenchmarks"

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
	runners = append(runners, runner{"FlexView", build.ProductTask(swift), "bin/" + swift, nil})
	needs = append(needs, build.ProductTask(swift))
	for _, unit := range build.RuntimeLibraries([]string{swift}) {
		needs = append(needs, build.LinkTask(unit))
	}
	name := "benchmark.layout." + build.Role
	return append(products, task.Task{
		Name: name, Role: build.Role, Configuration: "release", Group: "benchmark", Measures: true,
		Recipe: identity.Module + "/internal/layoutbench", Needs: needs, Tools: build.RequiredTools(),
		Outputs: []string{"summary", "samples"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			err := framework.Consume(env, consumed, "tree", needs...)
			return identity.Inputs{Consumed: consumed, Arguments: []string{os.Getenv("NUCLEUS_LAYOUT_RUN")}}, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			chain, err := build.RunEnvironment(ctx, env.Workspace)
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
			run := func(id string, r runner, mode, input, output string) error {
				command := process.Command{Path: filepath.Join(trees[r.producer], r.path), Args: append([]string{input, output, mode}, r.options...),
					Dir: dir, Env: append(slices.Clone(chain.Variables), chain.RuntimeVariables...), Isolated: chain.Isolated}
				return env.Execute(ctx, []task.Action{{Name: name + "." + id + "." + r.name, Class: task.Test, Exclusive: true, Command: command}})
			}
			return measure(dir, build.Role, runners, run)
		},
	})
}

const trials = 10

type result struct {
	Fixture, Engine, Operation, Metric string
	Count                              int
	P50ns, P95ns, P99ns, MaxNS         int64
	MedianOfMediansNS                  int64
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
	return result{workload, engine, key.operation, key.metric, n, rank(50), rank(95), rank(99), rank(100), median(medians)}
}

type execute func(id string, r runner, mode, input, output string) error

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

func (times timings) record(raw *bytes.Buffer, host string, f fixture, trial, order int, engine string, edits []edit, body []byte) error {
	fields := strings.Fields(string(body))
	if len(fields) != len(edits)*3 {
		return fmt.Errorf("%d durations for %d edits, expected three per edit", len(fields), len(edits))
	}
	for j, e := range edits {
		var parts [3]int64
		for k := range parts {
			value := fields[j*3+k]
			// Three phase durations must sum without overflowing int64.
			ns, err := strconv.ParseInt(value, 10, 62)
			if err != nil || ns < 0 {
				return fmt.Errorf("invalid sample %q", value)
			}
			parts[k] = ns
		}
		build, layout, apply := parts[0], parts[1], parts[2]
		if (e.label != "mount" && build != 0) || (e.label == "remove" && apply != 0) || (engine == "FlexView" && apply != 0) {
			return fmt.Errorf("unexpected timing phases at step %d (%s): %v", j, e.label, parts)
		}
		add := func(metric string, ns int64) {
			fmt.Fprintf(raw, "%s,%s,%d,%d,%s,%d,%s,%t,%s,%d\n", host, f.name, trial, order, engine, j, e.label, e.warmup, metric, ns)
			if e.warmup {
				return
			}
			key := series{e.label, metric}
			if len(times[key]) == trial {
				times[key] = append(times[key], nil)
			}
			times[key][trial] = append(times[key][trial], ns)
		}
		add("native", build+layout+apply)
		if e.label == "remove" {
			continue
		}
		if e.label == "mount" {
			add("construct", build)
		}
		if engine == "FlexView" {
			add("arrange", layout)
		} else {
			add("solve", layout)
			add("apply", apply)
		}
	}
	return nil
}

func measure(dir, host string, runners []runner, run execute) (map[string]string, error) {
	var results []result
	var raw bytes.Buffer
	fmt.Fprintln(&raw, "host,fixture,trial,order,engine,step,operation,warmup,metric,ns")
	input, output := filepath.Join(dir, "input"), filepath.Join(dir, "output")
	for _, f := range workloads() {
		for _, mode := range []string{"verify", "measure"} {
			count, skip, repeats := 1, 0, 2
			if mode == "measure" {
				count, skip, repeats = trials, 6, 24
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
			for trial := range count {
				for i, r := range trialOrder(runners, trial) {
					id := fmt.Sprintf("%s.%s.%d", f.name, mode, trial)
					if err := run(id, r, mode, input, output); err != nil {
						return nil, err
					}
					body, err := os.ReadFile(output)
					if err != nil {
						return nil, err
					}
					if err := os.Remove(output); err != nil {
						return nil, err
					}
					if mode == "verify" {
						if err := f.verify(bytes.NewReader(body), edits); err != nil {
							return nil, fmt.Errorf("%s %s: %w", f.name, r.name, err)
						}
						continue
					}
					if times[r.name] == nil {
						times[r.name] = timings{}
					}
					if err := times[r.name].record(&raw, host, f, trial, i, r.name, edits, body); err != nil {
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
	if err := os.WriteFile(files["samples"], raw.Bytes(), 0644); err != nil {
		return nil, err
	}
	return files, os.WriteFile(files["summary"], summary, 0644)
}
