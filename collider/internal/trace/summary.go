package trace

import (
	"cmp"
	"fmt"
	"io"
	"slices"
	"strings"
	"text/tabwriter"
	"time"
)

// Total is the time, occurrences, and bytes of one kind of work.
type Total struct {
	Seconds float64 `json:"seconds"`
	Count   int     `json:"count"`
	Bytes   int64   `json:"bytes,omitempty"`
	// Retries counts what the work repeated, by class.
	Retries             map[string]int `json:"retries,omitempty"`
	Requests            int            `json:"requests,omitempty"`
	DispatchWaitSeconds float64        `json:"dispatchWaitSeconds,omitempty"`
	TransportSeconds    float64        `json:"transportSeconds,omitempty"`
	// CPUSeconds is the processor time of the work's processes.
	CPUSeconds float64 `json:"cpuSeconds,omitempty"`
}

// RunSummary places one run among those summarized.
type RunSummary struct {
	ID       string `json:"id"`
	Host     string `json:"host"`
	Job      string `json:"job,omitempty"`
	Revision string `json:"revision,omitempty"`
	Attempt  string `json:"attempt,omitempty"`
	// State is the finished run's state, or interrupted.
	State           string       `json:"state"`
	WallSeconds     float64      `json:"wallSeconds"`
	FirstDiagnostic *float64     `json:"firstDiagnosticSeconds,omitempty"`
	Tests           []TestWindow `json:"tests,omitempty"`
	// PeakLoad and MinMemoryAvailableKB are the extremes of its pressure
	// samples.
	PeakLoad             float64       `json:"peakLoad,omitempty"`
	MinMemoryAvailableKB int64         `json:"minMemoryAvailableKB,omitempty"`
	PeakExecuting        int           `json:"peakExecuting,omitempty"`
	AfterActions         *AfterActions `json:"afterActions,omitempty"`
}

// AfterActions measures elapsed time after the final action. Publication
// spans can overlap each other and start before the last action ends.
type AfterActions struct {
	Seconds      float64 `json:"seconds"`
	Publications int     `json:"publications"`
}

// Open is a span an interrupted run never ended. The trace knows it lasted
// at least KnownSeconds; what followed is unknown.
type Open struct {
	Run          string  `json:"run"`
	Task         string  `json:"task"`
	Span         string  `json:"span"`
	Action       string  `json:"action,omitempty"`
	KnownSeconds float64 `json:"knownSeconds"`
}

// Step is one stretch of the critical path.
type Step struct {
	Run     string  `json:"run"`
	Task    string  `json:"task"`
	Span    string  `json:"span"`
	Seconds float64 `json:"seconds"`
}

// Handoff is a product one job produced and another awaited: the time from
// the producer settling it to the consumer seeing it.
type Handoff struct {
	Task     string  `json:"task"`
	Key      string  `json:"key"`
	Producer string  `json:"producer"`
	Consumer string  `json:"consumer"`
	Seconds  float64 `json:"seconds"`
}

// Duplicate is a key more than one run executed.
type Duplicate struct {
	Task    string   `json:"task"`
	Key     string   `json:"key"`
	Runs    []string `json:"runs"`
	Seconds float64  `json:"seconds"`
}

// Summary accounts for the time of one run, or of the jobs of one attempt
// joined by the products they exchanged.
type Summary struct {
	Runs []RunSummary `json:"runs"`
	// WallSeconds is from the first run's start to the last run's end;
	// RunnerSeconds is the sum of every run's own duration.
	WallSeconds   float64 `json:"wallSeconds"`
	RunnerSeconds float64 `json:"runnerSeconds"`
	// Spans and Actions total the ended spans by name and the actions by
	// class. Spans overlap, since tasks resolve at once, so their sum exceeds
	// the wall time; the critical path partitions it.
	Spans   map[string]Total `json:"spans"`
	Actions map[string]Total `json:"actions"`
	// Tasks counts the settled tasks by state, and Causes the tasks that
	// were not reused by why.
	Tasks  map[string]int `json:"tasks"`
	Causes map[string]int `json:"causes,omitempty"`
	// Execution time by what became of it: Reusable produced a result later
	// runs can take, Duplicate repeated a key another summarized run had
	// executed, Failed ended in a failure or was blocked by one, Cancelled
	// was interrupted, and Abandoned never settled before a run died.
	ReusableSeconds  float64     `json:"reusableSeconds"`
	DuplicateSeconds float64     `json:"duplicateSeconds"`
	FailedSeconds    float64     `json:"failedSeconds"`
	CancelledSeconds float64     `json:"cancelledSeconds"`
	AbandonedSeconds float64     `json:"abandonedSeconds"`
	Duplicates       []Duplicate `json:"duplicates,omitempty"`
	// Unknown lists what interrupted runs left open. KnownShare is the
	// share of the traced span time whose end the traces hold.
	Unknown    []Open  `json:"unknown,omitempty"`
	KnownShare float64 `json:"knownShare"`
	// Critical is the chain of work that decided when the last task
	// settled, earliest first; its steps sum to CriticalSeconds.
	Critical        []Step     `json:"critical"`
	CriticalSeconds float64    `json:"criticalSeconds"`
	Handoffs        []Handoff  `json:"handoffs,omitempty"`
	Exchanges       *Exchanges `json:"exchanges,omitempty"`
	// ClockUncertaintySeconds bounds the disagreement of the joined hosts'
	// wall clocks from below: the largest amount by which a consumer saw a
	// product before its producer settled it. Handoffs are exact to within
	// the true disagreement, which no trace can measure.
	ClockUncertaintySeconds float64 `json:"clockUncertaintySeconds"`
}

// topLevel are the spans a task passes through one after another; every
// other span runs inside one of them.
var topLevel = []string{
	SpanPrerequisites, SpanIdentity, SpanHost, SpanRemoteLookup, SpanVerify, SpanAwait,
	SpanLocalLookup, SpanHold, SpanExecute, SpanConfirm, SpanStore, SpanUpload, SpanCommitWait, SpanPublish, SpanShare,
}

func seconds(nanoseconds int64) float64 { return float64(nanoseconds) / float64(time.Second) }

// indexed is a run with its events arranged for the critical path.
type indexed struct {
	run     Run
	ready   map[string]int64
	offered map[string]int64
	settled map[string]Event
	spans   map[string][]Event
}

func index(run Run) indexed {
	result := indexed{run: run, ready: map[string]int64{}, offered: map[string]int64{}, settled: map[string]Event{}, spans: map[string][]Event{}}
	for _, event := range run.Events {
		switch {
		case event.Kind == KindReady:
			result.ready[event.Task] = event.At
		case event.Kind == KindOffer:
			result.offered[event.Task] = event.At
		case event.Kind == KindTask && event.Result != nil:
			result.settled[event.Task] = event
		case event.Kind == KindEnd && event.For == "" && slices.Contains(topLevel, event.Span):
			result.spans[event.Task] = append(result.spans[event.Task], event)
		}
	}
	for _, spans := range result.spans {
		slices.SortFunc(spans, func(a, b Event) int { return cmp.Compare(a.Start, b.Start) })
	}
	return result
}

// wall is the wall-clock time of a run's monotonic offset.
func (run indexed) wall(at int64) time.Time { return run.run.Header.Started.Add(time.Duration(at)) }

// Summarize accounts for runs: one run, or the jobs of one attempt.
func Summarize(runs []Run) Summary {
	summary := Summary{
		Spans: map[string]Total{}, Actions: map[string]Total{}, Tasks: map[string]int{}, Causes: map[string]int{},
	}
	if len(runs) == 0 {
		return summary
	}
	runs = slices.Clone(runs)
	slices.SortFunc(runs, func(a, b Run) int { return a.Header.Started.Compare(b.Header.Started) })
	indexes := make([]indexed, len(runs))
	first, last := runs[0].Header.Started, runs[0].Header.Started
	var closed, open float64
	type execution struct {
		run, task string
		seconds   float64
		at        time.Time
	}
	executed := map[string][]execution{}
	for i, run := range runs {
		indexes[i] = index(run)
		state := run.State
		if !run.Finished {
			state = "interrupted"
		}
		entry := RunSummary{
			Tests: testWindows(run),
			ID:    run.Header.ID, Host: run.Header.Host, Job: run.Header.Job, Revision: run.Header.Revision,
			Attempt: run.Header.Attempt, State: state, WallSeconds: seconds(run.End),
		}
		summary.RunnerSeconds += seconds(run.End)
		if end := run.Header.Started.Add(time.Duration(run.End)); end.After(last) {
			last = end
		}
		begun := map[int64]Event{}
		var lastAction int64 = -1
		for _, event := range run.Events {
			switch event.Kind {
			case KindDiagnostic:
				if entry.FirstDiagnostic == nil {
					at := seconds(event.At)
					entry.FirstDiagnostic = &at
				}
			case KindBegin:
				begun[event.ID] = event
				entry.PeakExecuting = max(entry.PeakExecuting, event.Executing)
			case KindEnd:
				delete(begun, event.ID)
				elapsed := seconds(event.At - event.Start)
				closed += elapsed
				total := summary.Spans[event.Span]
				total.Seconds += elapsed
				total.Count++
				total.Bytes += event.Bytes
				total.Requests += event.Requests
				total.DispatchWaitSeconds += seconds(event.DispatchWait)
				total.TransportSeconds += seconds(event.Transport)
				for class, count := range event.Retries {
					if total.Retries == nil {
						total.Retries = map[string]int{}
					}
					total.Retries[class] += count
				}
				summary.Spans[event.Span] = total
				if event.Span == SpanAction {
					lastAction = max(lastAction, event.At)
					class := cmp.Or(event.Class, ClassOther)
					total := summary.Actions[class]
					total.Seconds += elapsed
					total.Count++
					if event.Usage != nil {
						total.CPUSeconds += event.Usage.UserSeconds + event.Usage.SystemSeconds
					}
					summary.Actions[class] = total
				}
				if event.Span == SpanExecute && event.For == "" {
					// A completed recipe can still lose its publication or
					// be blocked by a prerequisite's failed publication.
					settled, ok := indexes[i].settled[event.Task]
					outcome := event.Outcome
					if outcome == "" && ok {
						outcome = settled.Result.State
					}
					switch outcome {
					case "failed", "blocked":
						summary.FailedSeconds += elapsed
					case "cancelled":
						summary.CancelledSeconds += elapsed
					default:
						if !ok {
							summary.AbandonedSeconds += elapsed
							continue
						}
						key := event.Task
						if settled.Result.Key != "" {
							key = settled.Result.Key
						}
						executed[key] = append(executed[key], execution{
							run: run.Header.ID, task: event.Task, seconds: elapsed, at: indexes[i].wall(event.At),
						})
					}
				}
			case KindTask:
				summary.Tasks[event.Result.State]++
				if event.Result.Cause != "" {
					summary.Causes[event.Result.Cause]++
				}
			case KindPressure:
				entry.PeakLoad = max(entry.PeakLoad, event.Pressure.Load1)
				if available := event.Pressure.MemoryAvailableKB; available > 0 && (entry.MinMemoryAvailableKB == 0 || available < entry.MinMemoryAvailableKB) {
					entry.MinMemoryAvailableKB = available
				}
			}
		}
		for _, event := range begun {
			known := seconds(run.End - event.At)
			open += known
			summary.Unknown = append(summary.Unknown, Open{
				Run: run.Header.ID, Task: event.Task, Span: event.Span, Action: event.Action, KnownSeconds: known,
			})
			if event.Span == SpanExecute && event.For == "" {
				summary.AbandonedSeconds += known
			}
		}
		if run.Finished && lastAction >= 0 && len(begun) == 0 {
			entry.AfterActions = &AfterActions{Seconds: seconds(run.End - lastAction)}
			for _, event := range run.Events {
				if event.Kind == KindEnd && event.Span == SpanPublish && event.At > lastAction {
					entry.AfterActions.Publications++
				}
			}
		}
		summary.Runs = append(summary.Runs, entry)
	}
	summary.WallSeconds = last.Sub(first).Seconds()
	summary.KnownShare = 1
	if closed+open > 0 {
		summary.KnownShare = closed / (closed + open)
	}
	slices.SortFunc(summary.Unknown, func(a, b Open) int {
		return cmp.Or(cmp.Compare(a.Run, b.Run), cmp.Compare(a.Task, b.Task), cmp.Compare(a.Span, b.Span), cmp.Compare(a.Action, b.Action))
	})
	for _, key := range slices.Sorted(func(yield func(string) bool) {
		for key := range executed {
			if !yield(key) {
				return
			}
		}
	}) {
		executions := executed[key]
		slices.SortFunc(executions, func(a, b execution) int { return a.at.Compare(b.at) })
		summary.ReusableSeconds += executions[0].seconds
		if len(executions) == 1 {
			continue
		}
		duplicate := Duplicate{Task: executions[0].task, Key: key}
		for i, execution := range executions {
			duplicate.Runs = append(duplicate.Runs, execution.run)
			if i > 0 {
				duplicate.Seconds += execution.seconds
			}
		}
		summary.DuplicateSeconds += duplicate.Seconds
		summary.Duplicates = append(summary.Duplicates, duplicate)
	}
	summary.critical(indexes)
	if len(indexes) > 1 {
		summary.Exchanges = exchanges(indexes)
	}
	return summary
}

// critical finds the run whose last task settled last and walks back from
// that task through the need, or the producing job, that released each step.
func (summary *Summary) critical(runs []indexed) {
	var final *indexed
	var task string
	var latest time.Time
	for i := range runs {
		for name, settled := range runs[i].settled {
			if at := runs[i].wall(settled.At); final == nil || at.After(latest) {
				final, task, latest = &runs[i], name, at
			}
		}
	}
	if final == nil {
		return
	}
	visited := map[string]bool{}
	var walk func(run *indexed, task string, until int64) []Step
	walk = func(run *indexed, task string, until int64) []Step {
		settled, ok := run.settled[task]
		if !ok || visited[run.run.Header.ID+"\x00"+task] {
			return nil
		}
		visited[run.run.Header.ID+"\x00"+task] = true
		var steps []Step
		add := func(span string, nanoseconds int64) {
			if nanoseconds > 0 {
				steps = append(steps, Step{Run: run.run.Header.ID, Task: task, Span: span, Seconds: seconds(nanoseconds)})
			}
		}
		// Local inputs can release a consumer before the producer settles.
		// A foreign reader and the final commit always use settlement.
		began := int64(0)
		var own []Event
		for _, span := range run.spans[task] {
			if span.Start >= until {
				break
			}
			if span.Span == SpanPrerequisites {
				began = span.At
				continue
			}
			own = append(own, span)
		}
		// A product another summarized run produced: the path continues in
		// that run, through the handoff.
		var before []Step
		joined := false
		// If a prerequisite finished during the commit wait, or while the
		// task waited to keep what it made of early outputs, its path
		// determined the rest. Earlier local work overlapped that path.
		for i, span := range slices.Backward(own) {
			needs := settled.Result.Needs
			switch span.Span {
			case SpanCommitWait:
			case SpanConfirm:
				needs = settled.Result.Early
			default:
				continue
			}
			release, released := run.lastNeed(needs, nil, span.Span == SpanConfirm)
			if released > span.Start && released <= span.At {
				before = walk(run, release, released)
				add("schedule", span.At-released)
				began, own, joined = span.At, own[i+1:], true
				break
			}
		}
		for i, span := range own {
			if span.Span != SpanAwait || span.Outcome != "" || settled.Result.Key == "" {
				continue
			}
			for j := range runs {
				producer := &runs[j]
				produced, ok := producer.settled[task]
				if producer == run || !ok || produced.Result.Key != settled.Result.Key || produced.Result.State != "executed" {
					continue
				}
				delay := run.wall(span.At).Sub(producer.wall(produced.At))
				if delay < 0 {
					summary.ClockUncertaintySeconds = max(summary.ClockUncertaintySeconds, -delay.Seconds())
					delay = 0
				}
				summary.Handoffs = append(summary.Handoffs, Handoff{
					Task: task, Key: settled.Result.Key, Producer: producer.run.Header.ID, Consumer: run.run.Header.ID, Seconds: delay.Seconds(),
				})
				before = append(walk(producer, task, produced.At), Step{Run: run.run.Header.ID, Task: task, Span: "handoff", Seconds: delay.Seconds()})
				began, own, joined = span.At, own[i+1:], true
				break
			}
			if joined {
				break
			}
		}
		if !joined {
			release, released := run.lastNeed(settled.Result.Needs, settled.Result.Early, !settled.Result.Awaited)
			if release != "" {
				before = walk(run, release, released)
				add("schedule", began-released)
			} else {
				add("schedule", began)
			}
		}
		cursor := began
		for _, span := range own {
			add("schedule", span.Start-cursor)
			// A consumer of early outputs starts inside the producer's run.
			ended := min(span.At, until)
			add(span.Span, ended-max(span.Start, cursor))
			cursor = max(cursor, ended)
		}
		add("schedule", until-cursor)
		return append(before, steps...)
	}
	for _, step := range walk(final, task, final.settled[task].At) {
		summary.CriticalSeconds += step.Seconds
		if last := len(summary.Critical) - 1; last >= 0 && summary.Critical[last].Run == step.Run &&
			summary.Critical[last].Task == step.Task && summary.Critical[last].Span == step.Span {
			summary.Critical[last].Seconds += step.Seconds
			continue
		}
		summary.Critical = append(summary.Critical, step)
	}
}

// lastNeed is the need that was usable last, and when. Those in early were
// usable once handed on.
func (run *indexed) lastNeed(needs, early []string, local bool) (string, int64) {
	var last string
	released := int64(-1)
	for _, need := range needs {
		producer, ok := run.settled[need]
		if !ok {
			continue
		}
		at := producer.At
		if ready, ok := run.ready[need]; ok && local {
			at = ready
		}
		if offered, ok := run.offered[need]; ok && slices.Contains(early, need) {
			at = offered
		}
		if at > released {
			last, released = need, at
		}
	}
	return last, released
}

// Write prints the summary for a person.
func (summary Summary) Write(output io.Writer) error {
	table := tabwriter.NewWriter(output, 0, 4, 2, ' ', 0)
	for _, run := range summary.Runs {
		name := run.ID
		if run.Job != "" {
			name += " (" + run.Job + ")"
		}
		fmt.Fprintf(table, "run %s\t%s\t%s\t%s\n", name, run.Host, run.State, duration(run.WallSeconds))
		if run.FirstDiagnostic != nil {
			fmt.Fprintf(table, "first diagnostic\t%s\n", duration(*run.FirstDiagnostic))
		}
		for _, test := range run.Tests {
			test.write(table)
		}
		if after := run.AfterActions; after != nil && after.Publications > 0 {
			fmt.Fprintf(table, "after last action\t%d publications ended\t\t%s\n", after.Publications, duration(after.Seconds))
		}
	}
	fmt.Fprintf(table, "wall time\t%s\n", duration(summary.WallSeconds))
	if len(summary.Runs) > 1 {
		fmt.Fprintf(table, "runner time\t%s\n", duration(summary.RunnerSeconds))
	}
	fmt.Fprintf(table, "executed, reusable\t%s\n", duration(summary.ReusableSeconds))
	for _, entry := range []struct {
		name    string
		seconds float64
	}{
		{"executed, duplicate", summary.DuplicateSeconds}, {"executed, failed", summary.FailedSeconds},
		{"executed, cancelled", summary.CancelledSeconds}, {"executed, abandoned", summary.AbandonedSeconds},
	} {
		if entry.seconds > 0 {
			fmt.Fprintf(table, "%s\t%s\n", entry.name, duration(entry.seconds))
		}
	}
	if err := table.Flush(); err != nil {
		return err
	}
	if len(summary.Tasks) > 0 {
		var states []string
		for _, state := range sortedKeys(summary.Tasks) {
			states = append(states, fmt.Sprintf("%d %s", summary.Tasks[state], state))
		}
		fmt.Fprintf(output, "tasks: %s\n", strings.Join(states, ", "))
	}
	if len(summary.Causes) > 0 {
		var causes []string
		for _, cause := range sortedKeys(summary.Causes) {
			causes = append(causes, fmt.Sprintf("%d %s", summary.Causes[cause], cause))
		}
		fmt.Fprintf(output, "not reused: %s\n", strings.Join(causes, ", "))
	}
	fmt.Fprintln(output, "\nwork, summed over tasks resolving at once:")
	table = tabwriter.NewWriter(output, 0, 4, 2, ' ', 0)
	for _, span := range sortedKeys(summary.Spans) {
		total := summary.Spans[span]
		detail := ""
		if total.Bytes > 0 {
			detail = fmt.Sprintf("%.1f MiB", float64(total.Bytes)/(1<<20))
		}
		if total.Requests > 0 {
			detail = strings.TrimSpace(detail + fmt.Sprintf(" %d requests, %s queued, %s to headers",
				total.Requests, duration(total.DispatchWaitSeconds), duration(total.TransportSeconds)))
		}
		for _, class := range sortedKeys(total.Retries) {
			detail = strings.TrimSpace(detail + fmt.Sprintf(" %d %s", total.Retries[class], class))
		}
		fmt.Fprintf(table, "  %s\t%s\t%d\t%s\n", span, duration(total.Seconds), total.Count, detail)
	}
	for _, class := range sortedKeys(summary.Actions) {
		total := summary.Actions[class]
		fmt.Fprintf(table, "  action: %s\t%s\t%d\t%s CPU\n", class, duration(total.Seconds), total.Count, duration(total.CPUSeconds))
	}
	if err := table.Flush(); err != nil {
		return err
	}
	if len(summary.Critical) > 0 {
		fmt.Fprintf(output, "\ncritical path, %s:\n", duration(summary.CriticalSeconds))
		table = tabwriter.NewWriter(output, 0, 4, 2, ' ', 0)
		for _, step := range summary.Critical {
			// What rounds to nothing is in the machine report.
			if step.Seconds >= 0.05 {
				fmt.Fprintf(table, "  %s\t%s\t%s\n", duration(step.Seconds), step.Span, step.Task)
			}
		}
		if err := table.Flush(); err != nil {
			return err
		}
	}
	if x := summary.Exchanges; x != nil {
		fmt.Fprintf(output, "\ncross-job waits: %d measured, %d missing, %d ambiguous, %d late starts, %d clock inversions", len(x.Samples), x.Missing, x.Ambiguous, x.Late, x.Inversions)
		if x.Median != nil {
			fmt.Fprintf(output, ", median %s", duration(*x.Median))
		}
		if x.P95 != nil {
			fmt.Fprintf(output, ", p95 %s", duration(*x.P95))
		}
		fmt.Fprintln(output)
	}
	for _, handoff := range summary.Handoffs {
		fmt.Fprintf(output, "handoff of %s from %s to %s took %s\n", handoff.Task, handoff.Producer, handoff.Consumer, duration(handoff.Seconds))
	}
	if summary.ClockUncertaintySeconds > 0 {
		fmt.Fprintf(output, "the hosts' clocks disagree by at least %s\n", duration(summary.ClockUncertaintySeconds))
	}
	for _, duplicate := range summary.Duplicates {
		fmt.Fprintf(output, "%s executed in %s: %s repeated\n", duplicate.Task, strings.Join(duplicate.Runs, ", "), duration(duplicate.Seconds))
	}
	if len(summary.Unknown) > 0 {
		fmt.Fprintf(output, "\nunknown: %d spans never ended; the traces hold %.1f%% of the span time\n", len(summary.Unknown), 100*summary.KnownShare)
		for _, open := range summary.Unknown {
			name := open.Span
			if open.Action != "" {
				name += " " + open.Action
			}
			fmt.Fprintf(output, "  %s %s ran at least %s in %s\n", open.Task, name, duration(open.KnownSeconds), open.Run)
		}
	}
	return nil
}

func sortedKeys[V any](values map[string]V) []string {
	keys := make([]string, 0, len(values))
	for key := range values {
		keys = append(keys, key)
	}
	slices.Sort(keys)
	return keys
}

func duration(seconds float64) string {
	return time.Duration(seconds * float64(time.Second)).Round(100 * time.Millisecond).String()
}
