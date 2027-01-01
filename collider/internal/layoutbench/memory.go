package layoutbench

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const probeSource = "integration-tests/rendering/Benchmarks/BenchmarkMetricsC/AllocationProbe.c"

func buildProbe(ctx context.Context, env *task.Env, name, dir string, chain framework.RunEnvironment, linux bool) (string, error) {
	compiler, flag, suffix := "/usr/bin/clang", "-dynamiclib", ".dylib"
	if linux {
		compiler, flag, suffix = filepath.Join(filepath.Dir(chain.Swiftc), "clang"), "-shared", ".so"
	}
	path := filepath.Join(dir, "memory"+suffix)
	command := process.Command{
		Path: compiler, Args: []string{"-O2", "-DLAYOUT_MEMORY", "-fPIC", flag, filepath.Join(env.Workspace, probeSource), "-o", path},
		Dir: dir, Env: chain.Variables, Isolated: chain.Isolated, Root: chain.Root,
	}
	return path, env.Execute(ctx, []task.Action{{Name: name + ".probe", Class: task.Compile, Command: command}})
}

func loadLibraries(cmd *process.Command, libraries []string, linux bool) {
	paths := strings.Join(libraries, ":")
	if linux {
		// Set the loader variable after entering Collider's execution environment.
		cmd.Args = slices.Concat([]string{"LD_PRELOAD=" + paths, cmd.Path}, cmd.Args)
		cmd.Path = "/usr/bin/env"
	} else {
		cmd.Env = append(cmd.Env, "DYLD_INSERT_LIBRARIES="+paths)
	}
}

func recordMemory(raw *bytes.Buffer, host string, f fixture, engine string, edits []edit, body []byte) error {
	in := bytes.NewReader(body)
	var baseline, peak int64
	hasMetrics := slices.ContainsFunc(f.nodes, func(n box) bool { return n.kind == measured || n.kind == shaped })
	for step := -1; step < len(edits); step++ {
		e := edit{label: "baseline"}
		if step >= 0 {
			e = edits[step]
		}
		var calls, measurements, heap, rss int64
		_, err := fmt.Fscan(in, &calls, &measurements, &heap, &rss)
		if err != nil || calls < 0 || measurements < 0 || heap <= 0 || rss <= 0 || rss < peak {
			return fmt.Errorf("invalid memory sample at step %d (%s): %d %d %d %d (%v)", step, e.label, calls, measurements, heap, rss, err)
		}
		if step == -1 {
			if calls != 0 || measurements != 0 {
				return fmt.Errorf("nonzero baseline counts")
			}
			baseline = heap
		}
		if e.label == "mount" && (calls == 0 || hasMetrics && measurements == 0) {
			return fmt.Errorf("missing mount observations at step %d: %d allocations, %d measurements", step, calls, measurements)
		}
		peak = rss
		fmt.Fprintf(raw, "%s,%s,%s,%d,%s,%t,%d,%d,%d,%d,%d\n", host, f.name, engine, step, e.label, e.warmup, calls, measurements, heap, heap-baseline, rss)
	}
	var extra string
	if _, err := fmt.Fscan(in, &extra); err != io.EOF {
		return fmt.Errorf("unexpected data after %d memory steps", len(edits))
	}
	return nil
}
