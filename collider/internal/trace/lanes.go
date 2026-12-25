package trace

import (
	"cmp"
	"fmt"
	"io"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"text/tabwriter"
	"time"
)

// A lane is a task that runs tests: one whose run records an action of the
// test class. Two executions of one lane under one key read the same sources,
// products and selection, so a failure beside a pass is evidence about the
// lane or the machine and not about a change. The comparison below finds
// those pairs in recorded runs. It reads records and decides nothing: it
// retries no lane and qualifies no product.

// classTest is the class of an action that runs tests; package task declares it.
const classTest = "test"

// The outcomes of an observation and the kinds of failure of a test's body.
const (
	OutcomePassed = "passed"
	OutcomeFailed = "failed"
	// FailureAssertion: the test program ran to its end and reported failure.
	FailureAssertion = "assertion"
	// FailureCrash: a signal ended the test program.
	FailureCrash = "crash"
	// FailureTimeout: the test program wrote nothing for the lane's bound.
	FailureTimeout = "timeout"
)

// Why a lane's settlement in a record is no observation.
const (
	// ExcludedReused: the record took the lane's result without running it.
	ExcludedReused = "reused"
	// ExcludedCancelled: the run was interrupted while the lane ran.
	ExcludedCancelled = "cancelled"
	// ExcludedBlocked: a prerequisite failed and the lane never ran.
	ExcludedBlocked = "blocked"
	// ExcludedRunner, ExcludedTransfer and ExcludedPublication: the lane
	// failed outside its tests: its program never reported, an input never
	// arrived, or its passing record was not stored.
	ExcludedRunner      = "runner"
	ExcludedTransfer    = "transfer"
	ExcludedPublication = "publication"
	// ExcludedIncomplete: the record ends before the lane settled, or holds
	// no ended test action for it.
	ExcludedIncomplete = "incomplete"
	// ExcludedKey, ExcludedRole and ExcludedDomain: the record ran the lane
	// under another key, on another role, or in another trust domain.
	ExcludedKey    = "another key"
	ExcludedRole   = "another role"
	ExcludedDomain = "another trust domain"
)

// Record is one run's trace with what places it among other runs.
type Record struct {
	Run Run
	// Domain is the trust domain the record was read under: a record never
	// names its own.
	Domain string
	// JobID and JobURL name the hosted job that wrote the record, when the
	// provider names exactly one.
	JobID  int64
	JobURL string
	// Logs maps each action whose log is retained to where to read it.
	Logs map[string]string
	// Source says where the record itself is: a directory or an artifact.
	Source string
}

// Conditions are facts of an execution that no key reads.
type Conditions struct {
	// Host is the role of the machine, and Mode how its run resolved.
	Host string   `json:"host,omitempty"`
	Mode []string `json:"mode,omitempty"`
	CPUs int      `json:"cpus,omitempty"`
	// Processor is the processor's model.
	Processor string `json:"processor,omitempty"`
	// OS, Kernel and Image describe the machine: Image is a hosted runner's
	// image and its version.
	OS     string `json:"os,omitempty"`
	Kernel string `json:"kernel,omitempty"`
	Image  string `json:"image,omitempty"`
	// Seed is the run's test seed; zero keeps each suite's default.
	Seed uint64 `json:"seed,omitempty"`
	// Local says the host's own toolchains keyed the lane.
	Local bool `json:"local,omitempty"`
	// Executing counts the tasks executing when the lane began, and Load1
	// and MemoryAvailableKB are the machine's last sample before its tests.
	Executing         int     `json:"executing,omitempty"`
	Load1             float64 `json:"load1,omitempty"`
	MemoryAvailableKB int64   `json:"memoryAvailableKB,omitempty"`
}

// LaneLog is where one test action's log is; an empty Location says the log
// is not retained with the record.
type LaneLog struct {
	Action   string `json:"action"`
	Location string `json:"location,omitempty"`
}

// Observation is one execution of a lane's tests in one run.
type Observation struct {
	Outcome string `json:"outcome"`
	// Failure is the kind of a failed test body, Action the action that
	// failed, and Error what its program reported.
	Failure string `json:"failure,omitempty"`
	Action  string `json:"action,omitempty"`
	Error   string `json:"error,omitempty"`
	// State is how the run settled the lane: executed, reproduced or failed.
	State string `json:"state"`
	// At is when the lane settled, and Seconds how long its tests ran.
	At       time.Time `json:"at"`
	Seconds  float64   `json:"seconds"`
	Revision string    `json:"revision,omitempty"`
	// Run is the run record, Attempt the hosted RUN-ATTEMPT and Job the
	// job's name among the attempt's.
	Run        string     `json:"run"`
	Attempt    string     `json:"attempt,omitempty"`
	Job        string     `json:"job,omitempty"`
	JobID      int64      `json:"jobID,omitempty"`
	JobURL     string     `json:"jobURL,omitempty"`
	Source     string     `json:"source,omitempty"`
	Logs       []LaneLog  `json:"logs"`
	Conditions Conditions `json:"conditions"`
}

// Exclusion is a record's settlement of a compared lane that is no
// observation, with why.
type Exclusion struct {
	Reason string `json:"reason"`
	// Detail is the state the run settled the lane in, or its error.
	Detail  string    `json:"detail,omitempty"`
	Key     string    `json:"key,omitempty"`
	Role    string    `json:"role,omitempty"`
	Domain  string    `json:"domain,omitempty"`
	At      time.Time `json:"at"`
	Run     string    `json:"run"`
	Attempt string    `json:"attempt,omitempty"`
	Job     string    `json:"job,omitempty"`
	JobID   int64     `json:"jobID,omitempty"`
}

// LaneComparison is every observation of one lane under one key, on one
// role, in one trust domain, earliest first.
type LaneComparison struct {
	Lane          string        `json:"lane"`
	Key           string        `json:"key"`
	Role          string        `json:"role"`
	Target        string        `json:"target,omitempty"`
	Configuration string        `json:"configuration,omitempty"`
	Domain        string        `json:"domain"`
	Observations  []Observation `json:"observations"`
	// Differs lists the conditions the observations do not share.
	Differs []string `json:"differs,omitempty"`
	// Excluded lists the other settlements of the lane among the records.
	Excluded []Exclusion `json:"excluded,omitempty"`
	// Notes say what a reader learned about the key outside the records,
	// such as which run the product store names as its producer.
	Notes []string `json:"notes,omitempty"`
}

// Lanes compares the executions of every lane that failed in the records.
type Lanes struct {
	// Records counts the run records compared.
	Records int `json:"records"`
	// Matches are the lanes with a failure and an independently executed
	// pass under one key. A match warrants investigation and establishes no
	// cause.
	Matches []LaneComparison `json:"matches"`
	// Unmatched are the lanes that failed with no such pass among the
	// records.
	Unmatched []LaneComparison `json:"unmatched"`
}

var (
	exitStatus = regexp.MustCompile(`(?:^|: )exit status ([0-9]+)$`)
	signalled  = regexp.MustCompile(`(?:^|: )signal: [a-z0-9 /]+(?: \(core dumped\))?$`)
)

// failureKind classifies what a failed test action reported: the kind of
// failure of the test's body, or none when the program never reported one,
// as when it could not start.
func failureKind(reported string) string {
	line, _, _ := strings.Cut(reported, "\n")
	switch {
	case strings.HasPrefix(line, "command silent for "):
		return FailureTimeout
	case signalled.MatchString(line):
		return FailureCrash
	}
	if match := exitStatus.FindStringSubmatch(line); match != nil {
		// A sandbox reports the signal that ended its program as 128 plus
		// the signal's number.
		if status, err := strconv.Atoi(match[1]); err == nil && status > 128 && status <= 192 {
			return FailureCrash
		}
		return FailureAssertion
	}
	return ""
}

// publication are the spans that store a lane's passing record.
var publication = []string{SpanStore, SpanUpload, SpanCommitWait, SpanPublish, SpanSign, SpanShare}

// settlement is how one record resolved one task.
type settlement struct {
	observation *Observation
	exclusion   *Exclusion
	// lane says the record ran a test action for the task.
	lane bool
	key  string
	role string
	// target and configuration describe the lane.
	target, configuration string
}

// Observed is what the comparison keeps of one record: how the run settled
// each task. A reader that holds many records keeps these and drops the
// traces.
type Observed struct {
	id, domain  string
	settlements map[string]settlement
}

// Observe reads how record resolved each task: an observation for a lane
// whose tests ran to a pass or a failure of their own, and for every other
// settlement why it is none.
func Observe(record Record) Observed {
	return Observed{
		id:     record.Run.Header.ID + "\x00" + record.Run.Header.Attempt + "\x00" + record.Domain,
		domain: record.Domain, settlements: observe(record),
	}
}

func observe(record Record) map[string]settlement {
	run := record.Run
	wall := func(at int64) time.Time { return run.Header.Started.Add(time.Duration(at)) }
	type action struct {
		name, outcome, reported string
		start, end              int64
		open                    bool
	}
	tests := map[string][]action{}
	open := map[int64]Event{}
	infrastructure := map[string]string{}
	executing := map[string]int{}
	settled := map[string]Event{}
	var samples []Event
	for _, event := range run.Events {
		switch event.Kind {
		case KindBegin:
			if event.Span == SpanAction && event.Class == classTest {
				open[event.ID] = event
			}
			if event.Span == SpanExecute && event.For == "" {
				executing[event.Task] = event.Executing
			}
		case KindEnd:
			switch {
			case event.Span == SpanAction && event.Class == classTest:
				delete(open, event.ID)
				tests[event.Task] = append(tests[event.Task], action{
					name: event.Action, outcome: event.Outcome, reported: event.Error, start: event.Start, end: event.At,
				})
			case event.Outcome == "failed" && (event.Span == SpanTransfer || event.Span == SpanExtract || event.Span == SpanAssemble) && event.For != "":
				infrastructure[event.For] = ExcludedTransfer
			case event.Outcome == "failed" && slices.Contains(publication, event.Span):
				infrastructure[event.Task] = ExcludedPublication
			}
		case KindTask:
			settled[event.Task] = event
		case KindPressure:
			samples = append(samples, event)
		}
	}
	for _, event := range open {
		tests[event.Task] = append(tests[event.Task], action{name: event.Action, start: event.At, open: true})
	}

	result := map[string]settlement{}
	exclude := func(at int64, reason, detail string) *Exclusion {
		return &Exclusion{
			Reason: reason, Detail: detail, At: wall(at), Domain: record.Domain,
			Run: run.Header.ID, Attempt: run.Header.Attempt, Job: run.Header.Job, JobID: record.JobID,
		}
	}
	for name, event := range settled {
		entry := settlement{
			key: event.Result.Key, role: event.Result.Role, target: event.Result.Target,
			configuration: event.Result.Configuration, lane: len(tests[name]) > 0,
		}
		ran := tests[name]
		slices.SortFunc(ran, func(a, b action) int { return cmp.Compare(a.start, b.start) })
		var failed *action
		unfinished := false
		var seconds float64
		for i := range ran {
			switch {
			case ran[i].open, ran[i].outcome == "cancelled":
				unfinished = true
			case ran[i].outcome == "failed" && failed == nil:
				failed = &ran[i]
			}
			if !ran[i].open {
				seconds += float64(ran[i].end-ran[i].start) / float64(time.Second)
			}
		}
		observation := func(outcome string) *Observation {
			observed := &Observation{
				Outcome: outcome, State: event.Result.State, At: wall(event.At), Seconds: seconds,
				Revision: run.Header.Revision, Run: run.Header.ID, Attempt: run.Header.Attempt, Job: run.Header.Job,
				JobID: record.JobID, JobURL: record.JobURL, Source: record.Source, Logs: []LaneLog{},
				Conditions: Conditions{
					Host: run.Header.Host, Mode: run.Header.Mode, CPUs: run.Header.CPUs, Processor: run.Header.Processor, OS: run.Header.OS,
					Kernel: run.Header.Kernel, Image: run.Header.Image, Seed: run.Header.Seed,
					Local: event.Result.Local, Executing: executing[name],
				},
			}
			for _, sample := range samples {
				if sample.At > ran[0].start {
					break
				}
				observed.Conditions.Load1 = sample.Pressure.Load1
				observed.Conditions.MemoryAvailableKB = sample.Pressure.MemoryAvailableKB
			}
			for _, test := range ran {
				// A failure links the log of the action that failed; the
				// others ran before it and passed.
				if failed == nil || test.name == failed.name {
					observed.Logs = append(observed.Logs, LaneLog{Action: test.name, Location: record.Logs[test.name]})
				}
			}
			return observed
		}
		switch state := event.Result.State; {
		case state == "hit" || state == "cached" || state == "handed off":
			entry.exclusion = exclude(event.At, ExcludedReused, state)
		case state == "cancelled" || unfinished:
			entry.exclusion = exclude(event.At, ExcludedCancelled, state)
		case state == "blocked":
			entry.exclusion = exclude(event.At, ExcludedBlocked, state)
		case len(ran) == 0:
			// Nothing says the task's tests began: a failure here happened
			// before them, and a pass ran none.
			reason := cmp.Or(infrastructure[name], ExcludedIncomplete)
			if state == "failed" && infrastructure[name] == "" {
				reason = ExcludedRunner
			}
			entry.exclusion = exclude(event.At, reason, cmp.Or(event.Result.Error, state))
		case state == "executed" || state == "reproduced":
			if failed != nil {
				entry.exclusion = exclude(event.At, ExcludedIncomplete, "a test action failed in a lane that "+state)
				break
			}
			entry.observation = observation(OutcomePassed)
		case state == "failed" && failed != nil:
			kind := failureKind(failed.reported)
			if kind == "" {
				entry.exclusion = exclude(event.At, ExcludedRunner, failed.reported)
				break
			}
			entry.observation = observation(OutcomeFailed)
			entry.observation.Failure, entry.observation.Action, entry.observation.Error = kind, failed.name, failed.reported
		case state == "failed":
			// Every test passed and the lane failed after them.
			entry.exclusion = exclude(event.At, cmp.Or(infrastructure[name], ExcludedPublication), event.Result.Error)
		default:
			entry.exclusion = exclude(event.At, ExcludedIncomplete, state)
		}
		result[name] = entry
	}
	// A lane whose tests began in a record that never settled it: the run
	// died, and what the lane would have reported is unknown.
	for name, ran := range tests {
		if _, ok := settled[name]; !ok {
			result[name] = settlement{lane: true, exclusion: exclude(ran[0].start, ExcludedIncomplete, "the record ends before the lane settled")}
		}
	}
	return result
}

// CompareLanes finds, among the observed records, every lane that failed in
// its tests, and gathers the other executions of that lane under the same
// key, on the same role and in the same trust domain. A record read twice
// counts once.
func CompareLanes(records []Observed) Lanes {
	type identity struct{ lane, key, role, domain string }
	lanes := Lanes{Matches: []LaneComparison{}, Unmatched: []LaneComparison{}}
	seen := map[string]bool{}
	groups := map[identity]*LaneComparison{}
	type other struct {
		lane      string
		entry     settlement
		exclusion Exclusion
	}
	var others []other
	for _, record := range records {
		if seen[record.id] {
			continue
		}
		seen[record.id] = true
		lanes.Records++
		for name, entry := range record.settlements {
			if entry.observation == nil {
				others = append(others, other{lane: name, entry: entry, exclusion: *entry.exclusion})
				continue
			}
			group := identity{name, entry.key, entry.role, record.domain}
			if groups[group] == nil {
				groups[group] = &LaneComparison{
					Lane: name, Key: entry.key, Role: entry.role, Target: entry.target,
					Configuration: entry.configuration, Domain: record.domain,
				}
			}
			groups[group].Observations = append(groups[group].Observations, *entry.observation)
		}
	}
	// A pass elsewhere is no observation of a compared lane: say why.
	failed := map[string][]identity{}
	for group, comparison := range groups {
		if slices.ContainsFunc(comparison.Observations, func(o Observation) bool { return o.Outcome == OutcomeFailed }) {
			failed[group.lane] = append(failed[group.lane], group)
		}
	}
	// elsewhere says what makes a settlement under one identity another lane
	// to a compared one, or nothing when it is the compared lane's own. A
	// settlement that never learned its key or role differs in neither.
	elsewhere := func(compared, settled identity) string {
		switch {
		case settled.domain != compared.domain:
			return ExcludedDomain
		case settled.role != "" && settled.role != compared.role:
			return ExcludedRole
		case settled.key != "" && settled.key != compared.key:
			return ExcludedKey
		}
		return ""
	}
	for _, entry := range others {
		for _, group := range failed[entry.lane] {
			exclusion := entry.exclusion
			exclusion.Key, exclusion.Role = entry.entry.key, entry.entry.role
			// Under another key it is another lane, however it settled there:
			// what it reused or lost says nothing of this key.
			if reason := elsewhere(group, identity{entry.lane, entry.entry.key, entry.entry.role, exclusion.Domain}); reason != "" {
				exclusion.Reason, exclusion.Detail = reason, exclusion.Reason
			}
			groups[group].Excluded = append(groups[group].Excluded, exclusion)
		}
	}
	for group, comparison := range groups {
		for _, same := range failed[group.lane] {
			if same == group {
				continue
			}
			// The lane ran its tests elsewhere, under what makes it another
			// lane to compare.
			reason := elsewhere(same, group)
			for _, observation := range comparison.Observations {
				groups[same].Excluded = append(groups[same].Excluded, Exclusion{
					Reason: reason, Detail: observation.Outcome, Key: group.key, Role: group.role, Domain: group.domain,
					At: observation.At, Run: observation.Run, Attempt: observation.Attempt, Job: observation.Job, JobID: observation.JobID,
				})
			}
		}
	}
	for group, comparison := range groups {
		if len(failed[group.lane]) == 0 || !slices.Contains(failed[group.lane], group) {
			continue
		}
		slices.SortFunc(comparison.Observations, func(a, b Observation) int {
			return cmp.Or(a.At.Compare(b.At), cmp.Compare(a.Run, b.Run))
		})
		slices.SortFunc(comparison.Excluded, func(a, b Exclusion) int {
			return cmp.Or(a.At.Compare(b.At), cmp.Compare(a.Run, b.Run), cmp.Compare(a.Reason, b.Reason))
		})
		comparison.Differs = differences(comparison.Observations)
		if slices.ContainsFunc(comparison.Observations, func(o Observation) bool { return o.Outcome == OutcomePassed }) {
			lanes.Matches = append(lanes.Matches, *comparison)
		} else {
			lanes.Unmatched = append(lanes.Unmatched, *comparison)
		}
	}
	order := func(a, b LaneComparison) int {
		return cmp.Or(cmp.Compare(a.Lane, b.Lane), cmp.Compare(a.Key, b.Key), cmp.Compare(a.Role, b.Role), cmp.Compare(a.Domain, b.Domain))
	}
	slices.SortFunc(lanes.Matches, order)
	slices.SortFunc(lanes.Unmatched, order)
	return lanes
}

// differences names each condition the observations do not share, with the
// values they hold, in the observations' order.
func differences(observations []Observation) []string {
	var differs []string
	compare := func(name string, value func(Conditions) string) {
		var values []string
		for _, observation := range observations {
			if held := value(observation.Conditions); !slices.Contains(values, held) {
				values = append(values, held)
			}
		}
		if len(values) > 1 {
			differs = append(differs, name+": "+strings.Join(values, ", "))
		}
	}
	text := func(read func(Conditions) string) func(Conditions) string {
		return func(conditions Conditions) string { return cmp.Or(read(conditions), "unrecorded") }
	}
	compare("host", text(func(c Conditions) string { return c.Host }))
	compare("mode", text(func(c Conditions) string { return strings.Join(c.Mode, "+") }))
	compare("processors", func(c Conditions) string { return strconv.Itoa(c.CPUs) })
	compare("processor model", text(func(c Conditions) string { return c.Processor }))
	compare("system", text(func(c Conditions) string { return c.OS }))
	compare("kernel", text(func(c Conditions) string { return c.Kernel }))
	compare("image", text(func(c Conditions) string { return c.Image }))
	compare("seed", func(c Conditions) string {
		if c.Seed == 0 {
			return "the suite's default"
		}
		return fmt.Sprintf("0x%x", c.Seed)
	})
	compare("toolchains", func(c Conditions) string {
		if c.Local {
			return "the host's own"
		}
		return "declared"
	})
	return differs
}

// place names the run, attempt and job a settlement belongs to.
func place(run, attempt, job string, jobID int64) string {
	var parts []string
	if hosted, number, ok := strings.Cut(attempt, "-"); ok {
		parts = append(parts, "run "+hosted+" attempt "+number)
	}
	if job != "" {
		name := "job " + job
		if jobID != 0 {
			name += fmt.Sprintf(" (%d)", jobID)
		}
		parts = append(parts, name)
	}
	return strings.Join(append(parts, "record "+run), ", ")
}

func (observation Observation) describe() string {
	result := observation.State
	if observation.Outcome == OutcomeFailed {
		result = observation.Failure + ": " + observation.Error
	}
	return result
}

func (conditions Conditions) describe() string {
	// A record says nothing of what it did not measure.
	var parts []string
	if conditions.CPUs > 0 {
		parts = append(parts, fmt.Sprintf("%d processors", conditions.CPUs))
	}
	if conditions.Load1 > 0 {
		parts = append(parts, fmt.Sprintf("load %.2f", conditions.Load1))
	}
	switch {
	case conditions.Executing == 1:
		parts = append(parts, "1 task executing")
	case conditions.Executing > 1:
		parts = append(parts, fmt.Sprintf("%d tasks executing", conditions.Executing))
	}
	for _, value := range []string{conditions.Processor, conditions.Image, conditions.OS, conditions.Kernel} {
		if value != "" {
			parts = append(parts, value)
		}
	}
	if conditions.Seed != 0 {
		parts = append(parts, fmt.Sprintf("seed 0x%x", conditions.Seed))
	}
	return strings.Join(parts, ", ")
}

// summarize says in a line each why the excluded settlements are no
// observation: one settlement with its place, and several that share a
// reason by their number and the latest of them. The comparison itself
// keeps every one.
func summarize(exclusions []Exclusion) []string {
	type reason struct{ reason, detail string }
	var order []reason
	counts := map[reason]int{}
	latest := map[reason]Exclusion{}
	for _, exclusion := range exclusions {
		why := reason{exclusion.Reason, exclusion.Detail}
		if counts[why] == 0 {
			order = append(order, why)
		}
		counts[why]++
		// The exclusions come earliest first.
		latest[why] = exclusion
	}
	var lines []string
	for _, why := range order {
		last := latest[why]
		line := fmt.Sprintf("no observation, %s (%s)", why.reason, why.detail)
		where := place(last.Run, last.Attempt, last.Job, last.JobID)
		if counts[why] == 1 {
			lines = append(lines, line+": "+where)
		} else {
			lines = append(lines, fmt.Sprintf("%s in %d records, most recently %s", line, counts[why], where))
		}
	}
	return lines
}

// Write prints the comparison for a person.
func (lanes Lanes) Write(output io.Writer) error {
	fmt.Fprintf(output, "%d records: %d lanes failed and passed under one key, %d failed with no pass among the records\n",
		lanes.Records, len(lanes.Matches), len(lanes.Unmatched))
	section := func(title string, comparisons []LaneComparison) error {
		if len(comparisons) == 0 {
			return nil
		}
		fmt.Fprintf(output, "\n%s\n", title)
		for _, comparison := range comparisons {
			fmt.Fprintf(output, "\n%s  %s  %s\n  key %s\n", comparison.Lane, comparison.Role, comparison.Domain, comparison.Key)
			table := tabwriter.NewWriter(output, 0, 4, 2, ' ', 0)
			for _, observation := range comparison.Observations {
				fmt.Fprintf(table, "  %s\t%s\t%s\t%s\n", observation.Outcome, observation.describe(),
					observation.At.UTC().Format(time.RFC3339), duration(observation.Seconds))
			}
			if err := table.Flush(); err != nil {
				return err
			}
			for _, observation := range comparison.Observations {
				fmt.Fprintf(output, "  %s at %s: %s", observation.Outcome, observation.At.UTC().Format(time.RFC3339),
					place(observation.Run, observation.Attempt, observation.Job, observation.JobID))
				if observation.Revision != "" {
					fmt.Fprintf(output, ", revision %s", observation.Revision)
				}
				fmt.Fprintln(output)
				if conditions := observation.Conditions.describe(); conditions != "" {
					fmt.Fprintf(output, "    %s\n", conditions)
				}
				if observation.JobURL != "" {
					fmt.Fprintf(output, "    job %s\n", observation.JobURL)
				}
				for _, log := range observation.Logs {
					fmt.Fprintf(output, "    log of %s: %s\n", log.Action, cmp.Or(log.Location, "not retained with the record"))
				}
			}
			for _, difference := range comparison.Differs {
				fmt.Fprintf(output, "  differs in %s\n", difference)
			}
			for _, line := range summarize(comparison.Excluded) {
				fmt.Fprintf(output, "  %s\n", line)
			}
			for _, note := range comparison.Notes {
				fmt.Fprintf(output, "  %s\n", note)
			}
		}
		return nil
	}
	if err := section("failed and passed under one key:", lanes.Matches); err != nil {
		return err
	}
	return section("failed with no pass among the records:", lanes.Unmatched)
}

// WriteMarkdown prints the comparison for a job summary: the same lanes,
// each job a link where it has an address. A summary holds limit bytes: the
// lanes that failed and passed come first, and the lanes that do not fit
// are counted, never dropped silently. A limit of zero holds everything.
func (lanes Lanes) WriteMarkdown(output io.Writer, limit int) {
	fmt.Fprintf(output, "%d run records compared: %d lanes failed and passed under one key, and %d failed with no pass among the records.\n",
		lanes.Records, len(lanes.Matches), len(lanes.Unmatched))
	link := func(text, address string) string {
		if strings.HasPrefix(address, "https://") {
			return "[" + text + "](" + address + ")"
		}
		return text
	}
	written, omitted := 0, 0
	section := func(title string, comparisons []LaneComparison) {
		headed := false
		for _, comparison := range comparisons {
			var lane strings.Builder
			fmt.Fprintf(&lane, "\n`%s` on %s in %s, key `%s`\n\n", comparison.Lane, comparison.Role, comparison.Domain, comparison.Key)
			fmt.Fprintln(&lane, "| Outcome | Result | Settled | Where | Conditions | Log |")
			fmt.Fprintln(&lane, "| --- | --- | --- | --- | --- | --- |")
			for _, observation := range comparison.Observations {
				var logs []string
				for _, log := range observation.Logs {
					logs = append(logs, cmp.Or(log.Location, "not retained"))
				}
				where := link(place(observation.Run, observation.Attempt, observation.Job, observation.JobID), observation.JobURL)
				fmt.Fprintf(&lane, "| %s | %s | %s | %s | %s | %s |\n", observation.Outcome, cell(observation.describe()),
					observation.At.UTC().Format(time.RFC3339), where, cell(observation.Conditions.describe()), cell(strings.Join(logs, "; ")))
			}
			for _, difference := range comparison.Differs {
				fmt.Fprintf(&lane, "\nDiffers in %s.\n", cell(difference))
			}
			for _, line := range summarize(comparison.Excluded) {
				fmt.Fprintf(&lane, "\nN%s.\n", cell(line[1:]))
			}
			for _, note := range comparison.Notes {
				fmt.Fprintf(&lane, "\n%s\n", cell(note))
			}
			if limit > 0 && written+lane.Len() > limit {
				omitted++
				continue
			}
			if !headed {
				fmt.Fprintf(output, "\n#### %s\n", title)
				headed = true
			}
			written += lane.Len()
			io.WriteString(output, lane.String())
		}
	}
	section("Failed and passed under one key", lanes.Matches)
	section("Failed with no pass among the records", lanes.Unmatched)
	if omitted > 0 {
		fmt.Fprintf(output, "\n%d more lanes do not fit in this summary. The comparison's JSON holds every lane.\n", omitted)
	}
}

// cell keeps recorded text inside one table cell.
func cell(text string) string {
	return strings.NewReplacer("|", "\\|", "\n", " ", "\r", " ", "`", "'", "<", "&lt;").Replace(text)
}
