package framework_test

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"testing"
	"text/tabwriter"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/environment"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/environmenttest"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/supervise"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winroot"
)

var (
	frontendTasks     = flag.String("frontend", "", "compile these framework tasks and everything they import with the driver and with direct frontends")
	frontendTrials    = flag.Int("frontend-trials", 1, "repeat the pair this many times, alternating which compiler goes first")
	frontendControl   = flag.Bool("frontend-control", false, "run the driver on both sides, which measures the noise of a pair")
	frontendAlone     = flag.Bool("frontend-alone", false, "build only the direct frontends' side, which the attested products judge, where the driver may not finish")
	frontendTested    = flag.String("frontend-configuration", framework.Release.Name, "build the test configuration of this name: release, debug, or either with -tracy")
	frontendUntrusted = flag.Bool("frontend-untrusted", false, "compare the compilers with each other alone, for a target whose products the store does not hold")
)

// TestFrontendProducts builds the real frameworks -frontend names twice, as
// production does and through direct frontends, and requires the same bytes
// in every output. The planner runs both as reproductions, so each side also
// has to match the attested product. Each compiler has an account cache of
// its own, with its own module cache. The run holds no credentials and
// publishes nothing, and a frontend that fails is never replaced by the
// driver.
func TestFrontendProducts(t *testing.T) {
	c := newComparison(t)
	candidate := &side{name: "frontend", account: c.account(), direct: true}
	if *frontendAlone {
		if *frontendUntrusted || *frontendControl {
			t.Fatal("the frontends alone have only the attested products to match")
		}
		// What the selection reads and does not name comes from the store.
		c.options.Await = 5 * time.Minute
		for range *frontendTrials {
			c.build(candidate)
		}
		c.measured(candidate)
		return
	}
	reference := &side{name: "driver", account: c.account()}
	if *frontendControl {
		candidate.name, candidate.direct = "control", false
	}
	for trial := range *frontendTrials {
		order := []*side{reference, candidate}
		if trial%2 == 1 {
			slices.Reverse(order)
		}
		for _, side := range order {
			c.build(side)
		}
		c.compare(reference, candidate)
		if t.Failed() {
			break
		}
	}
	c.report(reference, candidate)
}

// newComparison prepares to build the tasks -frontend names, and skips the
// test when it names none.
func newComparison(t *testing.T) *comparison {
	t.Helper()
	names := strings.Fields(*frontendTasks)
	if len(names) == 0 {
		t.Skip("name framework tasks with -frontend")
	}
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	c := &comparison{T: t, names: names, drivers: framework.KeepDrivers(t), audits: true, audited: map[string]int{}}
	for _, configuration := range []framework.Configuration{framework.Release, framework.Debug, framework.Release.Traced(), framework.Debug.Traced()} {
		if configuration.Name == *frontendTested {
			c.tested = configuration
		}
	}
	if c.tested.Name == "" {
		t.Fatalf("%s is no test configuration", *frontendTested)
	}
	// A hosted Windows job's name has its compiles admitted as a build's are.
	c.options = plan.Options{Workspace: workspace, Reproduce: !*frontendUntrusted, Job: os.Getenv("COLLIDER_JOB")}
	if c.options.Repository, err = product.OpenRepository("ghcr.io/bitmeadowhq/products", nil, nil); err != nil {
		t.Fatal(err)
	}
	if c.options.Verifier, err = product.NewVerifier(""); err != nil {
		t.Fatal(err)
	}
	return c
}

type comparison struct {
	*testing.T
	names   []string
	tested  framework.Configuration
	options plan.Options
	// drivers holds the driver's commands of each plan.
	drivers *framework.Drivers
	// warm keeps each account's results between builds, so that a build
	// executes only what an edit reaches.
	warm bool
	// audits has each lowered command checked against the driver's jobs.
	audits bool
	// swift are the tasks that compile Swift, whose compiler the sides
	// differ in. Every other task runs one command on both.
	swift map[string]bool

	mu sync.Mutex
	// audited is how many jobs the driver starts for each action the
	// lowering replaces.
	audited map[string]int
}

// side is one compiler's builds: an account of its own, the last build and
// its outputs, and what every build measured of each task.
type side struct {
	name, account string
	direct        bool
	session       *plan.Session
	outputs       map[string]string
	run           trace.Run
	trials        []map[string]measure
}

// measure is what one task's compiler actions used. Its wall time runs from
// the first action's start to the last one's end, and its peak is the
// largest single process's.
type measure struct {
	wall, cpu time.Duration
	peakKB    int64
	actions   int
}

// account returns an empty account cache that reads the role's toolchain
// from the account that holds it.
func (c *comparison) account() string {
	c.Helper()
	held, err := cache.Root()
	if err != nil {
		c.Fatal(err)
	}
	account := c.TempDir()
	switch runtime.GOOS {
	case "linux":
		for _, tree := range linuxroot.Compile.Trees() {
			environmenttest.Provisioned(c.T, tree)
		}
		err = os.Symlink(filepath.Join(held, environment.Section), filepath.Join(account, environment.Section))
	case "windows":
		// The trees stay where they are installed. Their recorded digests
		// save each account from hashing them again.
		err = os.CopyFS(filepath.Join(account, winroot.Records), os.DirFS(filepath.Join(held, winroot.Records)))
		if errors.Is(err, fs.ErrNotExist) {
			err = nil
		}
	case "darwin":
		// The toolchain is Xcode, which no account holds.
	default:
		c.Skip("the direct frontend is not qualified on this host")
	}
	if err != nil {
		c.Fatal(err)
	}
	return account
}

// compiles reports whether t compiles a Swift library, or a program's or a
// test suite's sources.
func compiles(t task.Task) bool {
	return slices.Contains(t.Outputs, "module") || strings.Contains(t.Name, ".objects.")
}

// build compiles the selection once through side's compiler.
func (c *comparison) build(side *side) {
	c.Helper()
	if side.session != nil {
		if err := side.session.Close(); err != nil {
			c.Fatal(err)
		}
		side.session = nil
	}
	c.Setenv(cache.Isolated, side.account)
	if !c.options.Reproduce && !c.warm {
		// Nothing makes the planner repeat a task but the want of its result.
		for _, section := range []string{"results", "products"} {
			if err := os.RemoveAll(filepath.Join(side.account, section)); err != nil {
				c.Fatal(err)
			}
		}
	}
	tasks := catalog.Local(c.tested, c.names)
	for i, t := range tasks {
		if compiles(t) {
			tasks[i] = c.through(side, t)
		}
	}
	c.swift = map[string]bool{}
	for _, t := range tasks {
		if compiles(t) {
			c.swift[t.Name] = true
		}
	}
	var log bytes.Buffer
	options := c.options
	options.Log = io.MultiWriter(&log, c.Output())
	session, err := plan.Run(c.Context(), options, tasks, c.names)
	if session != nil {
		side.session = session
		c.Cleanup(func() {
			if side.session == session {
				if err := session.Close(); err != nil {
					c.Error(err)
				}
			}
		})
	}
	if err != nil {
		c.Errorf("%s: %v", side.name, err)
	}
	if session == nil {
		c.FailNow()
	}
	side.outputs = map[string]string{}
	for _, result := range session.Results() {
		for slot, digest := range result.Outputs {
			side.outputs[result.Task+"/"+slot] = digest
		}
		if result.Diverged != nil {
			// The planner answers with the stored product's digests.
			side.outputs[result.Task+"/diverged"] = strings.Join(result.Diverged, " ")
		}
	}
	directory := ""
	for line := range strings.Lines(log.String()) {
		if run, ok := strings.CutPrefix(strings.TrimSpace(line), "Run: "); ok {
			directory = run
		}
	}
	run, err := trace.Load(directory)
	if err != nil {
		c.Fatalf("read the run's trace: %v", err)
	}
	c.Logf("%s ran as %s", side.name, filepath.Base(directory))
	side.run, side.trials = run, append(side.trials, c.measures(run))
}

// through has t compile with side's compiler. Both sides' tasks have the key
// a build's has, which holds the direct frontends. The run is given that plan
// with the driver's commands beside them, and executes one or the other. The
// first time it meets a command it also asks the driver which jobs it would
// start.
func (c *comparison) through(side *side, t task.Task) task.Task {
	inputs, run := t.Inputs, t.Run
	var encoded string
	t.Inputs = func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
		derived, err := inputs(ctx, env)
		if err == nil {
			encoded = derived.Arguments[0]
		}
		return derived, err
	}
	t.Run = func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
		var described compile.Plan
		if err := json.Unmarshal([]byte(encoded), &described); err != nil {
			return nil, err
		}
		if len(described.Commands) == 0 {
			// A C program.
			return run(ctx, env, directory)
		}
		described = c.drivers.WithDriver(described)
		if !side.direct {
			// The driver ends with its last frontend.
			described.Emits = ""
		}
		view := *env
		view.Execute = func(ctx context.Context, actions []task.Action) error {
			driver, lowered, err := c.split(described.Task, directory, actions)
			if err != nil {
				return err
			}
			if !side.direct {
				return env.Execute(ctx, driver)
			}
			if c.audits {
				for _, action := range driver {
					if err := c.audit(ctx, env, action, lowered); err != nil {
						return err
					}
				}
			}
			return env.Execute(ctx, lowered)
		}
		return framework.Execute(ctx, &view, t.Role, directory, described)
	}
	return t
}

// split tells the driver's actions among those of owner from the direct
// frontends', and gives them the names a compile has. The driver reads which
// object each source compiles to in a file.
func (c *comparison) split(owner, directory string, actions []task.Action) (driver, lowered []task.Action, err error) {
	prefix := owner + "." + framework.DriverPrefix
	for _, action := range actions {
		name, own := strings.CutPrefix(action.Name, prefix)
		if !own {
			lowered = append(lowered, action)
			continue
		}
		action.Name = owner + "." + name
		for i, after := range action.After {
			action.After[i] = owner + "." + strings.TrimPrefix(after, prefix)
		}
		if at := slices.Index(action.Command.Args, framework.Outputs); at >= 0 {
			args, objects := action.Command.Args[:at:at], action.Command.Args[at+1:]
			kind := "object"
			if slices.ContainsFunc(args, func(arg string) bool { return strings.HasPrefix(arg, "-lto=") }) {
				kind = "llvm-bc"
			}
			written := map[string]map[string]string{}
			for _, arg := range args {
				if filepath.Ext(arg) == ".swift" {
					written[arg] = map[string]string{kind: objects[len(written)]}
				}
			}
			encoded, err := json.Marshal(written)
			if err != nil {
				return nil, nil, err
			}
			mapping := filepath.Join(directory, "outputs.json")
			if err := os.WriteFile(mapping, encoded, 0o644); err != nil {
				return nil, nil, err
			}
			action.Command.Args = append(args, "-output-file-map", mapping)
		}
		driver = append(driver, action)
	}
	return driver, lowered, nil
}

const auditSuffix = ".jobs"

// audit compares the lowering of a driver action with the jobs the pinned
// driver prints for it, and leaves the products to judge a difference.
func (c *comparison) audit(ctx context.Context, env *task.Env, action task.Action, all []task.Action) error {
	c.mu.Lock()
	_, done := c.audited[action.Name]
	c.mu.Unlock()
	if done {
		return nil
	}
	// The scan for imports is a compile's last command and lowers to one.
	scan := strings.HasSuffix(action.Name, "."+compile.Scan)
	lowered := slices.DeleteFunc(slices.Clone(all), func(other task.Action) bool {
		return other.Func != nil || strings.HasSuffix(other.Name, "."+compile.Scan) != scan
	})
	return env.Execute(ctx, []task.Action{{Name: action.Name + auditSuffix, Func: func(ctx context.Context, log io.Writer) error {
		command := action.Command
		command.Args = append([]string{"-driver-print-jobs"}, command.Args...)
		var printed bytes.Buffer
		if _, err := (supervise.Runner{Silence: time.Minute}).Run(ctx, command, &printed); err != nil {
			return fmt.Errorf("print the driver's jobs: %w\n%s", err, printed.String())
		}
		started, differences := jobDifferences(printed.String(), lowered)
		c.mu.Lock()
		defer c.mu.Unlock()
		c.audited[action.Name] = started
		for _, difference := range differences {
			c.Errorf("%s: %s", action.Name, difference)
		}
		return nil
	}}})
}

// measures reads what each library's compile used from its run's trace.
func (c *comparison) measures(run trace.Run) map[string]measure {
	type span struct{ start, end int64 }
	spans, found := map[string]span{}, map[string]measure{}
	for _, event := range run.Events {
		if event.Kind != trace.KindEnd || event.Span != trace.SpanAction || event.Usage == nil || !c.swift[event.Task] {
			continue
		}
		m, seen := found[event.Task]
		at := spans[event.Task]
		if !seen || event.Start < at.start {
			at.start = event.Start
		}
		at.end = max(at.end, event.At)
		m.wall = time.Duration(at.end - at.start)
		m.cpu += time.Duration((event.Usage.UserSeconds + event.Usage.SystemSeconds) * float64(time.Second))
		m.peakKB = max(m.peakKB, event.Usage.MaxResidentKB)
		m.actions++
		spans[event.Task], found[event.Task] = at, m
	}
	return found
}

// compare requires the last build of each side to have written the same
// outputs, and names the members two archives disagree on. An output of
// neither compiler that differs is reported and judges neither: against the
// store, the planner already failed the side that did not reproduce it.
func (c *comparison) compare(reference, candidate *side) {
	c.Helper()
	if len(reference.outputs) == 0 {
		c.Fatal("the reference build produced nothing to compare")
	}
	names := slices.Sorted(maps.Keys(reference.outputs))
	for name := range candidate.outputs {
		if _, found := reference.outputs[name]; !found {
			c.Errorf("%s is only in the %s build", name, candidate.name)
		}
	}
	compared := 0
	for _, name := range names {
		want, got := reference.outputs[name], candidate.outputs[name]
		if got == want {
			compared++
			continue
		}
		owner, slot, _ := strings.Cut(name, "/")
		if !c.swift[owner] {
			c.Logf("%s does not reproduce: one command wrote %s, then %s", name, want, got)
			continue
		}
		c.Errorf("%s: %s wrote %s, %s wrote %q", name, reference.name, want, candidate.name, got)
		if err := c.members(reference, candidate, owner, slot); err != nil {
			c.Logf("%s: compare the members: %v", name, err)
		}
	}
	c.Logf("%d of %d outputs agree between %s and %s", compared, len(names), reference.name, candidate.name)
}

func (c *comparison) members(reference, candidate *side, owner, slot string) error {
	var trees [2]string
	for i, side := range []*side{reference, candidate} {
		path, err := side.session.Fetch(c.Context(), owner, slot)
		if err != nil {
			return err
		}
		trees[i] = filepath.Join(c.TempDir(), "members")
		if err := archive.Extract(path, trees[i]); err != nil {
			return err
		}
	}
	return filepath.WalkDir(trees[0], func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() {
			return err
		}
		member, err := filepath.Rel(trees[0], path)
		if err != nil {
			return err
		}
		before, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		after, err := os.ReadFile(filepath.Join(trees[1], member))
		if err != nil {
			c.Errorf("%s/%s: %v", owner, member, err)
			return nil
		}
		if !bytes.Equal(before, after) {
			at := 0
			for at < min(len(before), len(after)) && before[at] == after[at] {
				at++
			}
			c.Errorf("%s/%s differs from byte %d of %d and %d", owner, member, at, len(before), len(after))
		}
		return nil
	})
}

// measured logs what each library's compile used in each of one side's builds.
func (c *comparison) measured(side *side) {
	var text strings.Builder
	table := tabwriter.NewWriter(&text, 0, 0, 2, ' ', 0)
	fmt.Fprintf(table, "task\tbuild\twall\tCPU\tpeak MiB\tdriver jobs\t%s actions\n", side.name)
	for i, trial := range side.trials {
		for _, name := range slices.Sorted(maps.Keys(trial)) {
			m := trial[name]
			fmt.Fprintf(table, "%s\t%d\t%.2f\t%.2f\t%d\t%d\t%d\n", name, i+1, m.wall.Seconds(), m.cpu.Seconds(), m.peakKB/1024,
				c.audited[name+".compile"]+c.audited[name+".imports"], m.actions)
		}
	}
	table.Flush()
	c.Logf("%d outputs, seconds:\n%s", len(side.outputs), text.String())
}

// report logs each task's median measures on both sides and the paired
// differences between them.
func (c *comparison) report(reference, candidate *side) {
	pairs := min(len(reference.trials), len(candidate.trials))
	if pairs == 0 {
		return
	}
	of := func(side *side, name string, value func(measure) float64) []float64 {
		values := make([]float64, pairs)
		for i := range values {
			values[i] = value(side.trials[i][name])
		}
		return values
	}
	wall := func(m measure) float64 { return m.wall.Seconds() }
	cpu := func(m measure) float64 { return m.cpu.Seconds() }
	peak := func(m measure) float64 { return float64(m.peakKB) / 1024 }
	names := slices.SortedFunc(maps.Keys(reference.trials[0]), func(a, b string) int {
		return cmp.Or(cmp.Compare(reference.trials[0][b].cpu, reference.trials[0][a].cpu), strings.Compare(a, b))
	})
	var text strings.Builder
	table := tabwriter.NewWriter(&text, 0, 0, 2, ' ', 0)
	fmt.Fprintf(table, "task\twall %s\t%s\tCPU %[1]s\t%s\tpeak MiB %[1]s\t%s\tdriver jobs\t%[2]s actions\n", reference.name, candidate.name)
	for _, name := range names {
		fmt.Fprintf(table, "%s\t%.2f\t%.2f\t%.2f\t%.2f\t%.0f\t%.0f\t%d\t%d\n", name,
			median(of(reference, name, wall)), median(of(candidate, name, wall)),
			median(of(reference, name, cpu)), median(of(candidate, name, cpu)),
			median(of(reference, name, peak)), median(of(candidate, name, peak)),
			c.audited[name+".compile"]+c.audited[name+".imports"], candidate.trials[0][name].actions)
	}
	table.Flush()
	c.Logf("%d pairs, medians in seconds:\n%s", pairs, text.String())
	if pairs == 1 {
		return
	}
	// The first pair fills each account's module cache.
	text.Reset()
	fmt.Fprintf(table, "task\tmeasure\tmedian saved\trange\t95%% interval\tdifferences\n")
	for _, name := range names {
		for _, row := range []struct {
			name  string
			value func(measure) float64
		}{{"wall", wall}, {"CPU", cpu}, {"peak MiB", peak}} {
			before, after := of(reference, name, row.value), of(candidate, name, row.value)
			saved := make([]float64, pairs)
			for i := range saved {
				saved[i] = before[i] - after[i]
			}
			sorted := slices.Sorted(slices.Values(saved))
			interval := "unbounded"
			if low, bounded := signInterval(pairs); bounded {
				interval = fmt.Sprintf("%.2f to %.2f", sorted[low], sorted[pairs-1-low])
			}
			fmt.Fprintf(table, "%s\t%s\t%.2f\t%.2f to %.2f\t%s\t%.2f\n", name, row.name, median(saved), sorted[0], sorted[pairs-1], interval, saved)
		}
	}
	table.Flush()
	c.Logf("paired differences, %s less %s:\n%s", reference.name, candidate.name, text.String())
}

func median(values []float64) float64 {
	sorted := slices.Sorted(slices.Values(values))
	middle := len(sorted) / 2
	if len(sorted)%2 == 0 {
		return (sorted[middle-1] + sorted[middle]) / 2
	}
	return sorted[middle]
}

// signInterval is the index, from either end of n sorted paired differences,
// of the bounds of a two-sided 95% confidence interval on their median. No
// such interval has a bound below six pairs.
func signInterval(n int) (index int, bounded bool) {
	// term is the chance that exactly i of n fair signs are positive.
	term := 1.0
	for range n {
		term /= 2
	}
	tail := term
	for index = 0; 2*tail <= 0.05; index++ {
		term *= float64(n-index) / float64(index+1)
		tail += term
	}
	return index - 1, index > 0
}

func TestSignInterval(t *testing.T) {
	for n, want := range map[int]int{5: -1, 6: 0, 8: 0, 9: 1, 12: 2, 20: 5} {
		if index, bounded := signInterval(n); index != want || bounded != (want >= 0) {
			t.Errorf("%d pairs are bounded at %d (%t), want %d", n, index, bounded, want)
		}
	}
}
