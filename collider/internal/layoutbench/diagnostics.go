package layoutbench

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/layoutbench/reference"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const nativeViews = "LayoutWorkloads"

// WorkloadTasks isolates per-visit accounting from the phase clocks.
// The timed and memory processes both load the ordinary release libraries.
func WorkloadTasks(build framework.Build) []task.Task {
	modules := []string{swift, nativeViews}
	var tasks []task.Task
	check := "layout.diagnose." + build.Role
	shaping := reference.Shaping(build.Role).Name
	needs := []string{shaping}
	drivers := map[string][]runner{}
	for _, config := range []string{"release", "layout-diagnostics", "layout-phases"} {
		variant := build
		if config != "release" {
			variant.Configuration.Name = config
			define := strings.ToUpper(strings.ReplaceAll(config, "-", "_"))
			variant.Configuration.Swift = append(slices.Clone(build.Configuration.Swift), "-D"+define)
			if config == "layout-diagnostics" {
				// Replay callback order with the same split as the solve lane.
				variant.Configuration.Swift = append(variant.Configuration.Swift, "-DLAYOUT_SOLVE")
			}
			tasks = append(tasks, variant.Tasks(modules)...)
		}
		for _, unit := range variant.RuntimeLibraries(modules) {
			needs = append(needs, variant.LinkTask(unit))
		}
		for _, module := range modules {
			product := variant.ProductTask(module)
			needs = append(needs, product)
			drivers[module] = append(drivers[module], runner{config, product, "bin/" + module, nil})
		}
	}
	split := solveBuild(build)
	for _, unit := range split.RuntimeLibraries([]string{swift}) {
		needs = append(needs, split.LinkTask(unit))
	}
	needs = append(needs, split.ProductTask(swift))
	drivers[swift] = append(drivers[swift], runner{solver, split.ProductTask(swift), "bin/" + swift, nil})
	diagnose := task.Task{
		Name: check, Role: build.Role, Configuration: "layout-diagnostics", Group: "benchmark", Measures: true,
		Recipe: identity.Module + "/internal/layoutbench", Needs: needs, Tools: build.RequiredTools(), Outputs: []string{"work", "types", "replay", "record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			inputs := identity.Inputs{Consumed: map[string]string{}, Arguments: []string{os.Getenv("NUCLEUS_LAYOUT_RUN")}}
			return inputs, framework.Consume(env, inputs.Consumed, "tree", needs...)
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			run, err := executor(ctx, env, dir, check, build, needs, shaping, false)
			if err != nil {
				return nil, err
			}
			var evidence viewEvidence
			types := filepath.Join(dir, "types.csv")
			for group, fixtures := range [][]fixture{workloads(), append(viewWorkloads(), editBatch(), rowBatch())} {
				for _, f := range fixtures {
					module := modules[group]
					replay := slices.Clone(drivers[module])
					if evidence.header == "" {
						replay[1].options = []string{types}
					}
					if err := evidence.replayWork(dir, f, module == swift, replay, run); err != nil {
						return nil, fmt.Errorf("%s: %w", f.name, err)
					}
				}
			}
			files := map[string]string{"types": types}
			for name, data := range map[string]*bytes.Buffer{"work": &evidence.work, "replay": &evidence.trace, "record": &evidence.changes} {
				files[name] = filepath.Join(dir, name)
				if err := os.WriteFile(files[name], data.Bytes(), 0644); err != nil {
					return nil, err
				}
			}
			return files, nil
		},
	}
	name := "benchmark.layout-workloads." + build.Role
	driver := runner{"Retained", build.ProductTask(nativeViews), "bin/" + nativeViews, nil}
	release := []string{driver.producer}
	for _, unit := range build.RuntimeLibraries([]string{nativeViews}) {
		release = append(release, build.LinkTask(unit))
	}
	tools := build.RequiredTools()
	bench := task.Task{
		Name: name, Role: build.Role, Configuration: build.Configuration.Name, Group: "benchmark", Measures: true,
		Recipe: identity.Module + "/internal/layoutbench", Needs: append(slices.Clone(release), check), Tools: tools,
		Outputs: []string{"summary", "samples", "memory"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{probeSource})
			inputs := identity.Inputs{Sources: sources, Consumed: map[string]string{}, Arguments: []string{os.Getenv("NUCLEUS_LAYOUT_RUN")}}
			if err != nil {
				return inputs, err
			}
			if err := framework.Consume(env, inputs.Consumed, "work", check); err != nil {
				return inputs, err
			}
			return inputs, framework.Consume(env, inputs.Consumed, "tree", release...)
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			run, err := executor(ctx, env, dir, name, build, release, "", true)
			if err != nil {
				return nil, err
			}
			return measure(dir, build.Role, []runner{driver}, viewWorkloads(), []string{"memory", "measure"}, false, run)
		},
	}
	return append(tasks, runTask(diagnose), runTask(bench))
}

// All inputs and observations here come from the native view drivers. The
// record uses the same fixture order and identities as the storage controls.
type viewEvidence struct {
	work, trace, changes bytes.Buffer
	header               string
}

func (v *viewEvidence) replayWork(dir string, f fixture, common bool, drivers []runner, run execute) error {
	edits := f.trace(0, 2)
	input := filepath.Join(dir, "input")
	var data bytes.Buffer
	if err := f.write(&data, edits); err != nil {
		return err
	}
	if err := os.WriteFile(input, data.Bytes(), 0644); err != nil {
		return err
	}
	fmt.Fprintln(&v.trace, "fixture", f.name)
	v.trace.Write(data.Bytes())
	var expected []byte
	rows := make([]string, len(edits)+1)
	for index, driver := range drivers {
		output := filepath.Join(dir, f.name+"."+driver.name)
		if err := run(f.name, f, driver, "verify", input, output); err != nil {
			return err
		}
		body, err := os.ReadFile(output)
		if err != nil {
			return err
		}
		if common {
			if err := f.verify(bytes.NewReader(body), edits); err != nil {
				return err
			}
			changes, err := os.ReadFile(output + ".changes")
			if err != nil {
				return err
			}
			if index == 0 {
				if bytes.Count(changes, []byte("\n")) != len(edits) {
					return fmt.Errorf("incomplete changed sets")
				}
				fmt.Fprintln(&v.changes, f.name)
				v.changes.Write(changes)
			}
			body = append(body, changes...)
		}
		if index == 0 {
			expected = body
			fmt.Fprintln(&v.trace, "results")
			v.trace.Write(body)
			continue
		}
		if len(body) == 0 || !bytes.Equal(expected, body) {
			return fmt.Errorf("diagnostic and release deliveries differ")
		}
		if driver.name == solver {
			continue
		}
		if driver.name == "layout-diagnostics" {
			events, err := os.ReadFile(output + ".events")
			if err != nil {
				return err
			}
			if bytes.Count(events, []byte("step\n")) != len(edits) {
				return fmt.Errorf("incomplete callback trace")
			}
			v.trace.Write(events)
		}
		work, err := os.ReadFile(output + ".work")
		if err != nil {
			return err
		}
		lines := strings.Split(strings.TrimSuffix(string(work), "\n"), "\n")
		if len(lines) != len(rows) {
			return fmt.Errorf("got %d %s rows for %d steps", len(lines)-1, driver.name, len(edits))
		}
		for i, line := range lines {
			if index > 1 {
				rows[i] += ","
			}
			rows[i] += line
		}
	}
	return recordWork(&v.work, &v.header, f, edits, rows)
}

func recordWork(report *bytes.Buffer, header *string, f fixture, edits []edit, lines []string) error {
	if len(lines) != len(edits)+1 {
		return fmt.Errorf("incomplete replay")
	}
	if *header == "" {
		*header = lines[0]
		columns := strings.Split(*header, ",")
		for _, field := range []string{"hostCalls", "styleReads", "ruleReads", "stateAccesses", "hits", "misses", "displacements", "invalidatedEntries",
			"enqueueAttempts", "queuedEdits", "queueGrowths", "drainedEdits", "dirtyBranches", "invalidationVisits", "drainNs", "rootDistributions",
			"plansBuilt", "alternateBytes", "occupiedCells", "sizingNs", "placementNs", "solverNs", "invalidationNs", "deliveryNs", "hooksNs",
			"wrapLines", "reusedBreaks", "columnProbes", "rowProbes",
			"schedulerVisits", "frameWrites", "ancestorMarks", "frameRequests", "hookCalls"} {
			if !slices.Contains(columns, field) {
				return fmt.Errorf("missing diagnostic field %q", field)
			}
		}
		fmt.Fprintln(report, "fixture,step,operation,"+*header)
	}
	if *header != lines[0] {
		return fmt.Errorf("inconsistent diagnostic columns")
	}
	names := strings.Split(*header, ",")
	for step, e := range edits {
		fields := strings.Split(lines[step+1], ",")
		if len(fields) != len(names) {
			return fmt.Errorf("wrong diagnostic field count at step %d", step)
		}
		values := make(map[string]int)
		for i, field := range fields {
			value, err := strconv.Atoi(field)
			if _, seen := values[names[i]]; err != nil || value < 0 || seen {
				return fmt.Errorf("invalid %s at step %d", names[i], step)
			}
			values[names[i]] = value
		}
		if err := checkWork(f, e, values); err != nil {
			return fmt.Errorf("%s step %d: %w", e.label, step, err)
		}
		fmt.Fprintf(report, "%s,%d,%s,%s\n", f.name, step, e.label, lines[step+1])
	}
	return nil
}

func checkWork(f fixture, e edit, v map[string]int) error {
	calls := v["countReads"] + v["childReads"] + v["styleReads"] + v["ruleReads"] + v["stateAccesses"] + v["measurements"]
	if v["hostCalls"] != calls || v["measurements"] < v["remeasurements"] || v["changed"] < v["delivered"] ||
		v["hookCalls"] > v["schedulerVisits"] ||
		v["solverNs"] < v["sizingNs"]+v["placementNs"]+v["drainNs"] || v["displacements"] > v["stores"] ||
		v["queuedEdits"] > v["enqueueAttempts"] || v["dirtyBranches"] > v["invalidationVisits"] {
		return fmt.Errorf("inconsistent counters %v", v)
	}
	if f.name == "local-wrap" && e.label == "local" {
		if v["wrapLines"] != 1 || v["reusedBreaks"] != 15 || v["placementVisits"] != 17 || v["measurements"] != 1 {
			return fmt.Errorf("local edit escaped its line %v", v)
		}
	}
	if f.name == "content-rows" && e.label == "text" && (v["columnProbes"] != 0 || v["rowProbes"] != 1) {
		return fmt.Errorf("text edit reprobed unrelated cells %v", v)
	}
	if f.name == "edit-batch" {
		// Each path contains a leaf, its column and the shared root. The
		// size-only step leaves the root dirty for the following edit.
		distinct, branches, visits := len(e.changes), 0, 0
		switch e.label {
		case "repeat":
			distinct = 1
			fallthrough
		case "one", "size-only":
			branches, visits = 3, 3
		case "siblings":
			branches, visits = 4, 5
		case "branches":
			branches, visits = 5, 6
			if v["rootDistributions"] != 0 || v["placementVisits"] > 18 {
				return fmt.Errorf("independent columns revisited the feed %v", v)
			}
		case "after-query":
			branches, visits = 2, 3
		}
		if v["enqueueAttempts"] != len(e.changes) || v["queuedEdits"] != distinct || v["drainedEdits"] != distinct ||
			v["dirtyBranches"] != branches || v["invalidationVisits"] > visits ||
			(e.label != "mount" && v["measurements"] != distinct) ||
			v["queueGrowths"] > 1 || (e.label != "siblings" && v["queueGrowths"] != 0) {
			return fmt.Errorf("unexpected edit batch work %v", v)
		}
	}
	if f.name == "row-batch" {
		switch e.label {
		case "independent", "after-query":
			// Each changed label moves its trailing sibling. Only the three
			// affected rows and their six children need new assignments.
			if v["rootDistributions"] != 0 || v["sizingVisits"] > 6 || v["placementVisits"] > 9 ||
				v["plansBuilt"] > 6 || v["delivered"] != 6 || v["measurements"] != len(e.changes) {
				return fmt.Errorf("independent rows failed to contain the edit %v", v)
			}
		case "grow":
			if v["rootDistributions"] > 1 || v["delivered"] != 22 {
				return fmt.Errorf("incorrect row growth or duplicate feed work %v", v)
			}
		}
	}
	switch e.label {
	case "mount":
		if calls == 0 || v["delivered"] != len(f.nodes)-1 || v["misses"] == 0 || v["peakStackAndItemBytes"] == 0 || v["solverNs"] == 0 {
			return fmt.Errorf("missing mount observations %v", v)
		}
		if strings.HasPrefix(f.name, "nested-") && v["measurements"] > 2 {
			return fmt.Errorf("nested mount measured leaves %d times", v["measurements"])
		}
		if f.name == "occupancy-1024" && v["occupiedCells"] != 0 {
			return fmt.Errorf("explicit span populated the occupancy set")
		}
	case "sibling":
		if v["measurements"] != 1 {
			return fmt.Errorf("sibling edit measured %d leaves", v["measurements"])
		}
	case "clean":
		if calls != 0 || v["schedulerVisits"] != 0 || v["frameWrites"] != 0 {
			return fmt.Errorf("clean tree entered layout %v", v)
		}
	case "root-check":
		if v["styleReads"] != 0 || v["ruleReads"] != 0 || v["childReads"] != 0 || v["measurements"] != 0 || v["delivered"] != 0 {
			return fmt.Errorf("clean root revisited its subtree %v", v)
		}
	case "size-only", "size-repeat":
		if v["plansBuilt"] != 0 || v["placementVisits"] != 0 || v["changed"] != 0 || v["delivered"] != 0 {
			return fmt.Errorf("measurement built or published placement")
		}
		if e.label == "size-repeat" && (v["hits"] != 1 || v["misses"] != 0 || v["measurements"] != 0) {
			return fmt.Errorf("repeated measurement failed to reuse the root")
		}
	case "cascade":
		if v["freezeRounds"] > len(f.nodes)-1 {
			return fmt.Errorf("more freeze rounds than items")
		}
	}
	return nil
}
