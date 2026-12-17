package plan

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/explain"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/trace"
)

// recordedRun resolves every task of catalog as one recorded run and returns
// the run's directory.
func recordedRun(t *testing.T, ctx context.Context, p *planner, catalog []task.Task) (string, error) {
	t.Helper()
	session, err := p.open(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	selected := map[string]bool{}
	for _, declared := range catalog {
		selected[declared.Name] = true
	}
	return session.Dir(), p.conclude(ctx, catalog, selected, p.resolveAll(ctx, catalog, selected))
}

func summarized(t *testing.T, directories ...string) trace.Summary {
	t.Helper()
	var runs []trace.Run
	for _, directory := range directories {
		run, err := trace.Load(directory)
		if err != nil {
			t.Fatal(err)
		}
		runs = append(runs, run)
	}
	return trace.Summarize(runs)
}

// spans are the names of the ended spans of task in the run at directory.
func spans(t *testing.T, directory, name string) []string {
	t.Helper()
	run, err := trace.Load(directory)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, event := range run.Events {
		if event.Kind == trace.KindEnd && event.Task == name {
			names = append(names, event.Span)
		}
	}
	return names
}

// library reads the checkout's src/ and program reads library's output.
func editCatalog(root string, pause time.Duration) []task.Task {
	library := task.Task{
		Name: "library", Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"},
		Configuration: "release",
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{"src"})
			return identity.Inputs{Sources: sources}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			output := filepath.Join(directory, "out")
			return map[string]string{"out": output}, env.Execute(ctx, []task.Action{{
				Name: "library.compile", Class: task.Compile,
				Func: func(context.Context, io.Writer) error {
					time.Sleep(pause)
					data, err := os.ReadFile(filepath.Join(root, "src", "a.txt"))
					if err != nil {
						return err
					}
					return os.WriteFile(output, data, 0644)
				},
			}})
		},
	}
	program := task.Task{
		Name: "program", Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"},
		Needs: []string{"library"},
		Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
			consumed, err := env.Digest("library", "out")
			return identity.Inputs{Consumed: map[string]string{"library.out": consumed}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			library, err := env.Fetch(ctx, "library", "out")
			if err != nil {
				return nil, err
			}
			data, err := os.ReadFile(library)
			output := filepath.Join(directory, "out")
			return map[string]string{"out": output}, errors.Join(err, os.WriteFile(output, append(data, " linked"...), 0644))
		},
	}
	return []task.Task{library, program}
}

func writeSource(t *testing.T, root, body string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Join(root, "src"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "src", "a.txt"), []byte(body), 0644); err != nil {
		t.Fatal(err)
	}
}

// A local edit: the plan names the changed source beside the miss, the run
// that rebuilds explains its consumer's miss through the producer down to
// that source, in words and as JSON, and the run's trace accounts for its
// time. An unchanged rerun and a reclaimed result are told apart from a
// change.
func TestALocalEditIsExplainedDownToItsSource(t *testing.T) {
	root, baseline := planWorkspace(t)
	writeSource(t, root, "one")
	catalog := editCatalog(root, 20*time.Millisecond)
	ctx := context.Background()

	first := testPlanner(t, root, baseline, role.Linux, Options{})
	firstRun, err := recordedRun(t, ctx, first, catalog)
	if err != nil {
		t.Fatal(err)
	}
	if cause := first.results["library"].Cause; cause != CauseAbsent {
		t.Fatalf("a first build is %q, want absent", cause)
	}

	again := testPlanner(t, root, baseline, role.Linux, Options{})
	againRun, err := recordedRun(t, ctx, again, catalog)
	if err != nil || again.results["program"].State != StateCached {
		t.Fatalf("unchanged rerun: %+v, %v", again.results["program"], err)
	}
	if names := spans(t, againRun, "program"); slices.Contains(names, trace.SpanExecute) || !slices.Contains(names, trace.SpanLocalLookup) {
		t.Fatalf("an unchanged rerun traced %v", names)
	}
	before, err := explain.Load(firstRun)
	if err != nil {
		t.Fatal(err)
	}
	reused, err := explain.Load(againRun)
	if err != nil {
		t.Fatal(err)
	}
	if same := explain.Compare("program", before, reused); same.Verdict != "unchanged" || !strings.Contains(same.Outcome, "executed") || !strings.Contains(same.Outcome, "cached") {
		t.Fatalf("one key retrieved two ways: %+v", same)
	}

	writeSource(t, root, "two")
	dry := testPlanner(t, root, baseline, role.Linux, Options{DryRun: true})
	selected := map[string]bool{"library": true, "program": true}
	if err := dry.resolveAll(ctx, catalog, selected); err != nil {
		t.Fatal(err)
	}
	if planned := dry.results["library"]; planned.State != StatePending || planned.Cause != CauseChanged ||
		!slices.Contains(planned.Changed, "source src/a.txt changed") {
		t.Fatalf("the plan does not name the edit: %+v", planned)
	}
	if dry.session != nil {
		t.Fatal("a plan left a run record")
	}

	edited := testPlanner(t, root, baseline, role.Linux, Options{})
	editedRun, err := recordedRun(t, ctx, edited, catalog)
	if err != nil {
		t.Fatal(err)
	}
	if program := edited.results["program"]; program.State != StateExecuted || program.Cause != CauseChanged ||
		len(program.Changed) != 1 || !strings.HasPrefix(program.Changed[0], "consumed library.out: ") {
		t.Fatalf("the consumer's miss: %+v", program)
	}
	after, err := explain.Load(editedRun)
	if err != nil {
		t.Fatal(err)
	}
	explanation := explain.Compare("program", reused, after)
	leaves := explain.Leaves(explanation.Changes)
	if explanation.Verdict != "changed" || len(leaves) != 1 || leaves[0].Kind != explain.KindSource || leaves[0].Name != "src/a.txt" {
		t.Fatalf("the first changed input: %+v", explanation)
	}
	if explanation.Changes[0].Producer != "library" {
		t.Fatalf("the consumed output names no producer: %+v", explanation.Changes[0])
	}
	var human bytes.Buffer
	if err := explanation.Write(&human); err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{"program: key ", "  consumed library.out: ", " (library)\n", "    source src/a.txt changed\n"} {
		if !strings.Contains(human.String(), want) {
			t.Errorf("the explanation lacks %q:\n%s", want, human.String())
		}
	}
	machine, err := json.Marshal(explanation)
	if err != nil || !strings.Contains(string(machine), `"kind":"source","name":"src/a.txt"`) {
		t.Fatalf("the machine explanation: %s, %v", machine, err)
	}

	// The trace reconciles: every task settled, the executed time is all
	// reusable, and the critical path ends when the last task settled.
	summary := summarized(t, editedRun)
	if summary.Tasks[StateExecuted] != 2 || summary.Causes[CauseChanged] != 2 || summary.KnownShare != 1 || len(summary.Unknown) != 0 {
		t.Fatalf("summary: %+v", summary)
	}
	if summary.ReusableSeconds < 0.02 || summary.DuplicateSeconds+summary.FailedSeconds+summary.AbandonedSeconds != 0 {
		t.Fatalf("executed time: %+v", summary)
	}
	if compile := summary.Actions[task.Compile]; compile.Count != 1 || compile.Seconds < 0.02 {
		t.Fatalf("actions by class: %+v", summary.Actions)
	}
	run, err := trace.Load(editedRun)
	if err != nil {
		t.Fatal(err)
	}
	var settled int64
	for _, event := range run.Events {
		if event.Kind == trace.KindTask {
			settled = max(settled, event.At)
		}
	}
	if math.Abs(summary.CriticalSeconds-float64(settled)/1e9) > 1e-6 || summary.CriticalSeconds > summary.WallSeconds {
		t.Fatalf("the critical path is %.6fs; the last task settled at %.6fs of %.6fs", summary.CriticalSeconds, float64(settled)/1e9, summary.WallSeconds)
	}
	var path []string
	for _, step := range summary.Critical {
		path = append(path, step.Task+":"+step.Span)
	}
	if !slices.Contains(path, "library:execute") || !slices.Contains(path, "program:execute") ||
		slices.Index(path, "library:execute") > slices.Index(path, "program:execute") {
		t.Fatalf("critical path %v", path)
	}
	if run.Header.Host != role.Linux || !run.Finished || run.State != "passed" {
		t.Fatalf("header %+v, finished %v %q", run.Header, run.Finished, run.State)
	}
	// The record names no host-specific path.
	data, err := os.ReadFile(filepath.Join(editedRun, trace.File))
	if err != nil || bytes.Contains(data, []byte(root)) {
		t.Fatalf("the trace names the checkout's path: %v", err)
	}

	// A result the cache reclaimed is evicted, not changed.
	account, err := cache.Root()
	if err != nil {
		t.Fatal(err)
	}
	if err := os.RemoveAll(filepath.Join(account, "products")); err != nil {
		t.Fatal(err)
	}
	reclaimed := testPlanner(t, root, baseline, role.Linux, Options{DryRun: true})
	if err := reclaimed.resolveAll(ctx, catalog, selected); err != nil {
		t.Fatal(err)
	}
	if cause := reclaimed.results["library"].Cause; cause != CauseEvicted {
		t.Fatalf("a reclaimed result is %q, want evicted", cause)
	}
}

// One job produces while another awaits: joined by the key they exchanged,
// their traces give the handoff and a critical path that crosses from the
// consumer's job into the producer's. A remote hit resolves and verifies
// without executing, and an unproven product is untrusted.
func TestJobsJoinByTheProductsTheyExchange(t *testing.T) {
	root, baseline := planWorkspace(t)
	recipe := task.Task{
		Name: "recipe", Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"},
		Run: func(_ context.Context, _ *task.Env, directory string) (map[string]string, error) {
			time.Sleep(20 * time.Millisecond)
			output := filepath.Join(directory, "out")
			return map[string]string{"out": output}, os.WriteFile(output, []byte("built on linux"), 0644)
		},
	}
	consumer := task.Task{
		Name: "consumer", Role: role.MacOS, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"},
		Needs: []string{"recipe"},
		Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
			consumed, err := env.Digest("recipe", "out")
			return identity.Inputs{Consumed: map[string]string{"recipe": consumed}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			if _, err := env.Fetch(ctx, "recipe", "out"); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "out")
			return map[string]string{"out": output}, os.WriteFile(output, []byte("built on macOS"), 0644)
		},
	}
	ctx := context.Background()
	exchange := &memoryRun{files: map[string][]byte{}}

	linux := testPlanner(t, root, baseline, role.Linux, Options{Run: exchange, Attempt: "7-1", Job: "linux-x86_64"})
	linuxRun, err := recordedRun(t, ctx, linux, []task.Task{recipe})
	if err != nil {
		t.Fatal(err)
	}
	macOS := testPlanner(t, root, baseline, role.MacOS, Options{Run: exchange, Await: time.Minute, Attempt: "7-1", Job: "macos-arm64"})
	macOS.named["consumer"], macOS.poll = true, time.Millisecond
	macOSRun, err := recordedRun(t, ctx, macOS, []task.Task{recipe, consumer})
	if err != nil || macOS.results["recipe"].State != StateHanded || macOS.results["consumer"].State != StateExecuted {
		t.Fatalf("macOS: %+v, %v", macOS.results["recipe"], err)
	}

	summary := summarized(t, macOSRun, linuxRun)
	if len(summary.Runs) != 2 || summary.Runs[0].Job != "linux-x86_64" || summary.Runs[0].Attempt != "7-1" {
		t.Fatalf("runs: %+v", summary.Runs)
	}
	if len(summary.Handoffs) != 1 || summary.Handoffs[0].Producer != filepath.Base(linuxRun) ||
		summary.Handoffs[0].Consumer != filepath.Base(macOSRun) || summary.Handoffs[0].Key != linux.results["recipe"].Key {
		t.Fatalf("handoffs: %+v", summary.Handoffs)
	}
	var path []string
	for _, step := range summary.Critical {
		path = append(path, step.Run+":"+step.Task+":"+step.Span)
	}
	produced := slices.Index(path, filepath.Base(linuxRun)+":recipe:execute")
	handed := slices.Index(path, filepath.Base(macOSRun)+":recipe:handoff")
	consumed := slices.Index(path, filepath.Base(macOSRun)+":consumer:execute")
	if produced < 0 || handed < produced || consumed < handed {
		t.Fatalf("the path does not cross the jobs: %v", path)
	}
	if summary.RunnerSeconds <= summary.Runs[0].WallSeconds || summary.DuplicateSeconds != 0 || len(summary.Duplicates) != 0 {
		t.Fatalf("runner time %v of %+v, duplicates %v", summary.RunnerSeconds, summary.Runs, summary.Duplicates)
	}
	if transfers := spans(t, macOSRun, "recipe"); !slices.Contains(transfers, trace.SpanAwait) || !slices.Contains(transfers, trace.SpanTransfer) {
		t.Fatalf("the consumer's job traced %v for the awaited product", transfers)
	}

	// A second job that executes the same key is duplicate work.
	duplicate := testPlanner(t, root, baseline, role.Linux, Options{Publish: true})
	duplicate.Publish = false
	if err := os.RemoveAll(os.Getenv("XDG_CACHE_HOME")); err != nil {
		t.Fatal(err)
	}
	duplicateRun, err := recordedRun(t, ctx, duplicate, []task.Task{recipe})
	if err != nil {
		t.Fatal(err)
	}
	if joined := summarized(t, linuxRun, duplicateRun); len(joined.Duplicates) != 1 || joined.DuplicateSeconds < 0.02 ||
		joined.ReusableSeconds < 0.02 {
		t.Fatalf("two executions of one key: %+v", joined)
	}

	// A remote hit: found and verified, never executed.
	hit := testPlanner(t, root, baseline, role.MacOS, Options{})
	hit.lookup = func(_ context.Context, key string) (product.VerifiedProduct, error) {
		return product.VerifiedProduct{
			Metadata: product.Metadata{TaskKey: key, Outputs: map[string]oci.Descriptor{"out": {Digest: digest.FromString("published")}}},
			Resolved: 2 * time.Millisecond, Verified: 3 * time.Millisecond,
			// The spans carry the store's own measurements.
		}, nil
	}
	hitRun, err := recordedRun(t, ctx, hit, []task.Task{recipe})
	if err != nil || hit.results["recipe"].State != StateHit {
		t.Fatalf("remote hit: %+v, %v", hit.results["recipe"], err)
	}
	found := summarized(t, hitRun)
	if found.Tasks[StateHit] != 1 || found.Spans[trace.SpanExecute].Count != 0 ||
		math.Abs(found.Spans[trace.SpanVerify].Seconds-0.003) > 0.002 || found.Spans[trace.SpanRemoteLookup].Count != 1 {
		t.Fatalf("a remote hit traced %+v", found.Spans)
	}
	if timing := hit.results["recipe"].Timing; timing.LookupSeconds != 0.002 || timing.VerifySeconds != 0.003 {
		t.Fatalf("a remote hit's timing: %+v", timing)
	}

	// A product without a valid proof is untrusted, and the store failing
	// is unavailable; neither is absent.
	fresh := recipe
	fresh.Name = "fresh"
	unproven := testPlanner(t, root, baseline, role.Linux, Options{DryRun: true})
	unproven.lookup = func(context.Context, string) (product.VerifiedProduct, error) {
		return product.VerifiedProduct{Resolved: time.Millisecond, Verified: time.Millisecond}, product.ErrUnproven
	}
	if result, err := unproven.resolve(ctx, fresh); err != nil || result.Cause != CauseUntrusted {
		t.Fatalf("an unproven product: %+v, %v", result, err)
	}
	down := testPlanner(t, root, baseline, role.Linux, Options{})
	down.lookup = func(context.Context, string) (product.VerifiedProduct, error) {
		return product.VerifiedProduct{}, errors.New("connection refused")
	}
	if result, err := down.resolve(ctx, fresh); err == nil || result.Cause != CauseUnavailable {
		t.Fatalf("an unreachable store: %+v, %v", result, err)
	}
}

// A producer that fails ends the awaiting job at once: the failure, the
// time it cost, and the tasks it blocked are in both jobs' traces, apart
// from cancellation.
func TestAFailedProducerIsTracedInBothJobs(t *testing.T) {
	root, baseline := planWorkspace(t)
	recipe := task.Task{
		Name: "recipe", Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"},
		Run: func(ctx context.Context, env *task.Env, _ string) (map[string]string, error) {
			return nil, env.Execute(ctx, []task.Action{{
				Name: "recipe.compile", Class: task.Compile,
				Func: func(_ context.Context, log io.Writer) error {
					time.Sleep(10 * time.Millisecond)
					fmt.Fprintln(log, "the compiler crashed")
					return errors.New("exit status 1")
				},
			}})
		},
	}
	consumer := task.Task{
		Name: "consumer", Role: role.MacOS, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"},
		Needs: []string{"recipe"},
	}
	ctx := context.Background()
	exchange := &memoryRun{files: map[string][]byte{}}
	linux := testPlanner(t, root, baseline, role.Linux, Options{Run: exchange})
	linuxRun, err := recordedRun(t, ctx, linux, []task.Task{recipe})
	if err == nil {
		t.Fatal("the failing producer passed")
	}
	macOS := testPlanner(t, root, baseline, role.MacOS, Options{Run: exchange, Await: time.Minute})
	macOS.named["consumer"], macOS.poll = true, time.Millisecond
	macOSRun, err := recordedRun(t, ctx, macOS, []task.Task{recipe, consumer})
	if err == nil || macOS.results["consumer"].State != StateBlocked {
		t.Fatalf("the awaiting job: %v, %+v", err, macOS.results["consumer"])
	}

	produced := summarized(t, linuxRun)
	if produced.Tasks[StateFailed] != 1 || produced.FailedSeconds < 0.01 || produced.ReusableSeconds != 0 || produced.CancelledSeconds != 0 {
		t.Fatalf("the producer's job: %+v", produced)
	}
	if produced.Runs[0].State != "failed" {
		t.Fatalf("the producer's run is %q", produced.Runs[0].State)
	}
	awaited := summarized(t, macOSRun)
	if awaited.Tasks[StateFailed] != 1 || awaited.Tasks[StateBlocked] != 1 || awaited.Spans[trace.SpanExecute].Count != 0 {
		t.Fatalf("the awaiting job: %+v", awaited)
	}
	run, err := trace.Load(macOSRun)
	if err != nil {
		t.Fatal(err)
	}
	failed := false
	for _, event := range run.Events {
		if event.Kind == trace.KindEnd && event.Span == trace.SpanAwait {
			failed = event.Outcome == "failed" && strings.Contains(event.Error, "the job producing it failed")
		}
	}
	if !failed {
		t.Fatal("the await span does not carry the producer's failure")
	}
}

// An interrupted attempt keeps what it completed. Interrupted by a signal,
// its run is cancelled and its stopped work is cancelled, never failed.
// Killed, its trace has no finish: the work under way is unknown past the
// last event and counted abandoned, and everything settled before stays.
func TestAnInterruptedAttemptKeepsCompletedWorkAndMarksTheRestUnknown(t *testing.T) {
	root, baseline := planWorkspace(t)
	entered, leave := make(chan struct{}), make(chan struct{})
	build := func(name string, blocks bool, needs ...string) task.Task {
		return task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"}, Needs: needs,
			Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
				return identity.Inputs{Arguments: []string{name}}, nil
			},
			Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
				output := filepath.Join(directory, "out")
				return map[string]string{"out": output}, env.Execute(ctx, []task.Action{{
					Name: name + ".compile", Class: task.Compile,
					Func: func(ctx context.Context, _ io.Writer) error {
						time.Sleep(10 * time.Millisecond)
						if blocks {
							close(entered)
							select {
							case <-leave:
							case <-ctx.Done():
								return ctx.Err()
							}
						}
						return os.WriteFile(output, []byte(name), 0644)
					},
				}})
			},
		}
	}
	catalog := []task.Task{build("first", false), build("second", true, "first"), build("third", false, "second")}
	ctx, cancel := context.WithCancel(context.Background())
	p := testPlanner(t, root, baseline, role.Linux, Options{})
	type outcome struct {
		directory string
		err       error
	}
	done := make(chan outcome, 1)
	go func() {
		directory, err := recordedRun(t, ctx, p, catalog)
		done <- outcome{directory, err}
	}()
	<-entered
	time.Sleep(10 * time.Millisecond)
	// A run samples the machine's pressure as it goes, which is also the
	// last moment a killed run's trace knows about.
	p.samplePressure()()

	// What a killed run leaves is what its directory holds now.
	p.mu.Lock()
	live := p.session.Dir()
	p.mu.Unlock()
	killed := filepath.Join(t.TempDir(), filepath.Base(live))
	if err := os.CopyFS(killed, os.DirFS(live)); err != nil {
		t.Fatal(err)
	}
	abandoned := summarized(t, killed)
	if abandoned.Runs[0].State != "interrupted" || abandoned.Tasks[StateExecuted] != 1 || abandoned.ReusableSeconds < 0.01 {
		t.Fatalf("a killed run lost its completed work: %+v", abandoned)
	}
	var unknown []string
	for _, open := range abandoned.Unknown {
		unknown = append(unknown, open.Task+":"+open.Span)
	}
	if !slices.Contains(unknown, "second:execute") || !slices.Contains(unknown, "second:action") || !slices.Contains(unknown, "third:prerequisites") {
		t.Fatalf("a killed run's open spans: %v", unknown)
	}
	if abandoned.AbandonedSeconds < 0.01 || abandoned.KnownShare >= 1 || abandoned.KnownShare <= 0 {
		t.Fatalf("abandoned %.3fs, known share %.3f", abandoned.AbandonedSeconds, abandoned.KnownShare)
	}
	var report bytes.Buffer
	if err := abandoned.Write(&report); err != nil || !strings.Contains(report.String(), "unknown: ") ||
		!strings.Contains(report.String(), "second execute ran at least") {
		t.Fatalf("the report hides what is unknown: %v\n%s", err, report.String())
	}
	if kept, err := explain.Load(killed); err != nil || kept["first"].Key != p.results["first"].Key {
		t.Fatalf("a killed run lost the identities it resolved: %v, %v", kept, err)
	}

	cancel()
	interrupted := <-done
	cancelled := summarized(t, interrupted.directory)
	if cancelled.Runs[0].State != "cancelled" || cancelled.CancelledSeconds < 0.01 || cancelled.FailedSeconds != 0 ||
		cancelled.Tasks["cancelled"] != 1 || cancelled.Tasks[StateFailed] != 0 || cancelled.Tasks[StateExecuted] != 1 {
		t.Fatalf("an interrupted run: %+v", cancelled)
	}
	if len(cancelled.Unknown) != 0 {
		t.Fatalf("a concluded run left spans open: %+v", cancelled.Unknown)
	}
}

// A signal cancels the run and not the command's own context. What a recipe
// does itself between its actions, such as a download it waits on, ends
// with the run's actions instead of outliving the interrupt.
func TestAnInterruptReachesWhatARecipeDoesOutsideItsActions(t *testing.T) {
	root, baseline := planWorkspace(t)
	entered := make(chan struct{})
	catalog := []task.Task{{
		Name: "acquires", Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"},
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Arguments: []string{"acquires"}}, nil
		},
		Run: func(ctx context.Context, _ *task.Env, _ string) (map[string]string, error) {
			close(entered)
			select {
			case <-ctx.Done():
				return nil, ctx.Err()
			case <-time.After(30 * time.Second):
				return nil, errors.New("the interrupt never reached the recipe")
			}
		},
	}}
	p := testPlanner(t, root, baseline, role.Linux, Options{})
	type outcome struct {
		directory string
		err       error
	}
	done := make(chan outcome, 1)
	go func() {
		directory, err := recordedRun(t, context.Background(), p, catalog)
		done <- outcome{directory, err}
	}()
	<-entered
	if err := syscall.Kill(os.Getpid(), syscall.SIGINT); err != nil {
		t.Fatal(err)
	}
	interrupted := <-done
	if interrupted.err != nil && strings.Contains(interrupted.err.Error(), "never reached") {
		t.Fatal(interrupted.err)
	}
	// The signal stopped the task: its record does not say it failed.
	cancelled := summarized(t, interrupted.directory)
	if cancelled.Runs[0].State != "cancelled" || cancelled.Tasks["cancelled"] != 1 || cancelled.Tasks[StateFailed] != 0 {
		t.Fatalf("an interrupted recipe: %+v", cancelled)
	}
}
