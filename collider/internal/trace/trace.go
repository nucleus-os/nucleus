// Package trace records what a run spent its time on, as it happens, and
// reads those records back. A run appends one JSON event a line to
// trace.jsonl in its run directory: a header, the begin and end of every
// span of work, each task's settled result, samples of the machine's
// pressure, and a finish. An interrupted run keeps every event it wrote; its
// trace has no finish, and the spans it left open have no known end.
//
// Events carry offsets on the run's monotonic clock, in nanoseconds since
// its start, and the header carries the one wall-clock time that places the
// run beside the runs of other jobs. A trace is evidence about a run and is
// never an input to one: nothing in it enters a key.
package trace

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// File is the trace's name in a run directory.
const File = "trace.jsonl"

// The kinds of event.
const (
	KindRun   = "run"
	KindBegin = "begin"
	KindEnd   = "end"
	KindReady = "ready"
	// KindOffer is when a task's early outputs became usable.
	KindOffer      = "offer"
	KindTask       = "task"
	KindPressure   = "pressure"
	KindFinish     = "finish"
	KindDiagnostic = "diagnostic"
	KindTest       = "test"
)

// The spans of a task's resolution, in the order a task passes through them.
// Transfer, extract, slot, and action occur inside another task's execute
// span, on behalf of the task For names.
const (
	// SpanPrerequisites is the wait for usable inputs.
	SpanPrerequisites = "prerequisites"
	// SpanIdentity derives the task's inputs and key.
	SpanIdentity = "identity"
	// SpanHost compares the host's toolchains with the declared ones.
	SpanHost = "host"
	// SpanRemoteLookup resolves the key's tag on the product store.
	SpanRemoteLookup = "lookup.remote"
	// SpanVerify verifies the product's proof and metadata.
	SpanVerify = "verify"
	// SpanAwait waits for another job to produce the key.
	SpanAwait = "await"
	// SpanLocalLookup looks the key up among this account's results.
	SpanLocalLookup = "lookup.local"
	// SpanHold waits for the checkout or a machine resource.
	SpanHold = "hold"
	// SpanExecute runs the task's recipe.
	SpanExecute = "execute"
	// SpanSlot waits for one of the run's execution slots.
	SpanSlot = "slot"
	// SpanAction runs one of the recipe's actions.
	SpanAction = "action"
	// SpanTransfer stages a producer's output, checking its digest.
	SpanTransfer = "transfer"
	// SpanExtract extracts a producer's tree.
	SpanExtract = "extract"
	// SpanAssemble assembles an environment tree the account lacks from the
	// checkout's pins, acquiring what the account has not kept. Its task is
	// the tree's name.
	SpanAssemble = "assemble"
	// SpanConfirm waits, before keeping anything, for the tasks whose early
	// outputs the task started on to end.
	SpanConfirm = "confirm"
	// SpanStore digests the outputs and admits them to the account cache.
	SpanStore = "store"
	// SpanUpload stages content by digest. SpanCommitWait waits for
	// prerequisites to settle before signing and tagging the manifest.
	SpanUpload     = "upload"
	SpanCommitWait = "commit.wait"
	// SpanPublish exposes the product; SpanSign, inside it, proves it.
	SpanPublish = "publish"
	SpanSign    = "sign"
	// SpanShare hands the result to the run's other jobs.
	SpanShare = "share"
)

// ClassOther is the class of an action whose recipe declares none; package
// task declares the others.
const ClassOther = "other"

// Header describes the run a trace belongs to.
type Header struct {
	// ID is the run directory's name.
	ID string `json:"id"`
	// Started is the wall-clock time the monotonic offsets count from.
	Started time.Time `json:"started"`
	// Host is the role of the machine.
	Host string `json:"host"`
	// Revision is the checkout's commit, with "+changes" when its tracked
	// files differ from it.
	Revision string `json:"revision,omitempty"`
	// Attempt and Job name the hosted run attempt and its job.
	Attempt string `json:"attempt,omitempty"`
	Job     string `json:"job,omitempty"`
	// Mode says how the run resolves: publish, share, fetch-only, reproduce.
	Mode []string `json:"mode,omitempty"`
	CPUs int      `json:"cpus"`
	// Processor is the processor's model. Time compares between machines
	// only where it is the same.
	Processor string `json:"processor,omitempty"`
	// OS and Kernel are the machine's system and kernel releases, and Image
	// a hosted runner's image with its version. No key reads them: they
	// tell two executions of one key apart.
	OS     string `json:"os,omitempty"`
	Kernel string `json:"kernel,omitempty"`
	Image  string `json:"image,omitempty"`
	// Seed is the test seed the run gave its lanes; zero keeps each
	// suite's default.
	Seed uint64 `json:"seed,omitempty"`
}

// Usage is what an action's processes consumed.
type Usage struct {
	UserSeconds   float64 `json:"userSeconds"`
	SystemSeconds float64 `json:"systemSeconds"`
	// MaxResidentKB is the largest resident set of any one process.
	MaxResidentKB int64 `json:"maxResidentKB,omitempty"`
}

// Pressure is a sample of the machine: its load, its available memory, the
// share of the last ten seconds some task stalled on each resource, and the
// free space of the checkout's filesystem and the account cache's.
type Pressure struct {
	Load1             float64 `json:"load1"`
	MemoryTotalKB     int64   `json:"memoryTotalKB,omitempty"`
	MemoryAvailableKB int64   `json:"memoryAvailableKB,omitempty"`
	CPUStall          float64 `json:"cpuStall,omitempty"`
	MemoryStall       float64 `json:"memoryStall,omitempty"`
	IOStall           float64 `json:"ioStall,omitempty"`
	CheckoutFreeKB    int64   `json:"checkoutFreeKB,omitempty"`
	CacheFreeKB       int64   `json:"cacheFreeKB,omitempty"`
}

// Read is one producer output a task's key consumed.
type Read struct {
	Producer string `json:"producer"`
	Slot     string `json:"slot"`
	Digest   string `json:"digest"`
}

// Task is a task's settled result.
type Task struct {
	Key           string `json:"key,omitempty"`
	Role          string `json:"role,omitempty"`
	Group         string `json:"group,omitempty"`
	Configuration string `json:"configuration,omitempty"`
	Target        string `json:"target,omitempty"`
	State         string `json:"state"`
	// Miss is why the store had no product, and Cause why nothing was reused.
	Miss    string   `json:"miss,omitempty"`
	Cause   string   `json:"cause,omitempty"`
	Local   bool     `json:"local,omitempty"`
	Awaited bool     `json:"awaited,omitempty"`
	Needs   []string `json:"needs,omitempty"`
	// Early are the needs whose early outputs alone the task waited for.
	Early   []string          `json:"early,omitempty"`
	Reads   []Read            `json:"reads,omitempty"`
	Outputs map[string]string `json:"outputs,omitempty"`
	Error   string            `json:"error,omitempty"`
}

// Event is one line of a trace.
type Event struct {
	Kind string `json:"kind"`
	// At is when the event happened: for an end, when the span ended.
	At   int64   `json:"at"`
	Run  *Header `json:"run,omitempty"`
	Task string  `json:"task,omitempty"`
	Span string  `json:"span,omitempty"`
	// ID pairs a span's begin with its end.
	ID int64 `json:"id,omitempty"`
	// Start is when an ended span began.
	Start int64 `json:"start,omitempty"`
	// For is the task on whose behalf the span ran, when not Task's own.
	For    string `json:"for,omitempty"`
	Action string `json:"action,omitempty"`
	Class  string `json:"class,omitempty"`
	// Test names a runner event. Its At is receipt time, not CPU time.
	Test  string `json:"test,omitempty"`
	Bytes int64  `json:"bytes,omitempty"`
	// Retries counts what a span repeated, by class: requests a service
	// throttled, requests it failed transiently, transfers that restarted,
	// and polls for a product not yet there.
	Retries map[string]int `json:"retries,omitempty"`
	// Paced requests in this operation and their summed queue and
	// transport durations in nanoseconds, excluding response body reads.
	Requests     int   `json:"requests,omitempty"`
	DispatchWait int64 `json:"dispatchWait,omitempty"`
	Transport    int64 `json:"transport,omitempty"`
	// Outcome is how an ended span ended, when not successfully: failed,
	// cancelled, missing, unproven, unavailable.
	Outcome string `json:"outcome,omitempty"`
	Error   string `json:"error,omitempty"`
	// Executing counts the tasks executing when a span began.
	Executing int       `json:"executing,omitempty"`
	Usage     *Usage    `json:"usage,omitempty"`
	Result    *Task     `json:"result,omitempty"`
	Pressure  *Pressure `json:"pressure,omitempty"`
	// State is a finished run's state.
	State string `json:"state,omitempty"`
}

// Recorder appends a run's events. A nil Recorder records nothing, which is
// how a run that keeps no record, such as a plan, traces.
type Recorder struct {
	mu      sync.Mutex
	file    *os.File
	encoder *json.Encoder
	start   time.Time
	redact  func(string) string
	next    int64
	err     error
}

// Create starts the trace of the run in directory with its header. redact
// rewrites every free-form string before it is written: it removes secrets
// and host-specific paths.
func Create(directory string, header Header, redact func(string) string) (*Recorder, error) {
	file, err := os.OpenFile(filepath.Join(directory, File), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0600)
	if err != nil {
		return nil, err
	}
	if redact == nil {
		redact = func(value string) string { return value }
	}
	recorder := &Recorder{file: file, encoder: json.NewEncoder(file), start: time.Now(), redact: redact}
	header.Started = recorder.start.UTC()
	recorder.Emit(Event{Kind: KindRun, Run: &header})
	return recorder, recorder.err
}

// Now is the run's monotonic clock.
func (recorder *Recorder) Now() int64 {
	if recorder == nil {
		return 0
	}
	return int64(time.Since(recorder.start))
}

// Emit appends event, stamped now unless it carries its own time.
func (recorder *Recorder) Emit(event Event) {
	if recorder == nil {
		return
	}
	recorder.mu.Lock()
	defer recorder.mu.Unlock()
	recorder.emit(event)
}

func (recorder *Recorder) emit(event Event) {
	if event.At == 0 && event.Kind != KindRun {
		event.At = int64(time.Since(recorder.start))
	}
	event.Error = recorder.redact(event.Error)
	if event.Test != "" {
		event.Test = recorder.redact(event.Test)
	}
	if event.Result != nil {
		result := *event.Result
		result.Error = recorder.redact(result.Error)
		event.Result = &result
	}
	if recorder.err == nil && recorder.file != nil {
		recorder.err = recorder.encoder.Encode(event)
	}
}

// Span is a span of work in progress.
type Span struct {
	recorder *Recorder
	event    Event
}

// Begin opens a span of task's resolution and records that it began, so a
// run that ends without ending it shows what it was doing.
func (recorder *Recorder) Begin(task, span string, detail Event) *Span {
	if recorder == nil {
		return nil
	}
	recorder.mu.Lock()
	defer recorder.mu.Unlock()
	recorder.next++
	detail.Kind, detail.Task, detail.Span, detail.ID = KindBegin, task, span, recorder.next
	detail.At = max(int64(time.Since(recorder.start)), 1)
	recorder.emit(detail)
	return &Span{recorder: recorder, event: detail}
}

// End closes the span with what it found: an outcome when it did not
// succeed, the bytes it moved, and what its processes used.
func (span *Span) End(result Event) {
	span.end(0, result)
}

// EndAt closes the span at a moment already past.
func (span *Span) EndAt(at int64, result Event) {
	if span != nil {
		span.end(max(at, span.event.At), result)
	}
}

func (span *Span) end(at int64, result Event) {
	if span == nil {
		return
	}
	event := span.event
	event.Kind, event.Start, event.At, event.Executing = KindEnd, span.event.At, at, 0
	event.Bytes, event.Retries, event.Outcome, event.Error, event.Usage = result.Bytes, result.Retries, result.Outcome, result.Error, result.Usage
	event.Requests, event.DispatchWait, event.Transport = result.Requests, result.DispatchWait, result.Transport
	span.recorder.Emit(event)
}

// Complete records a span that began and ended at moments already past.
func (recorder *Recorder) Complete(task, span string, start, end int64, result Event) {
	if recorder == nil {
		return
	}
	recorder.mu.Lock()
	defer recorder.mu.Unlock()
	recorder.next++
	result.Kind, result.Task, result.Span, result.ID = KindEnd, task, span, recorder.next
	result.Start, result.At = max(start, 1), max(end, start, 1)
	recorder.emit(result)
}

// Fail closes the span with err's outcome: cancelled when the run was
// interrupted, failed otherwise, and nothing when err is nil.
func (span *Span) Fail(err error, cancelled bool) {
	switch {
	case err == nil:
		span.End(Event{})
	case cancelled:
		span.End(Event{Outcome: "cancelled"})
	default:
		span.End(Event{Outcome: "failed", Error: err.Error()})
	}
}

// Finish records that the run concluded in state and closes the trace.
func (recorder *Recorder) Finish(state string) error {
	if recorder == nil {
		return nil
	}
	recorder.Emit(Event{Kind: KindFinish, State: state})
	recorder.mu.Lock()
	defer recorder.mu.Unlock()
	err := errors.Join(recorder.err, recorder.file.Close())
	recorder.file = nil
	return err
}

// Run is one run's trace, read back.
type Run struct {
	Header Header
	Events []Event
	// Finished says the run concluded; State is how.
	Finished bool
	State    string
	// End is the last moment the trace knows about.
	End int64
}

// Load reads the trace of the run in directory. A final line cut short by
// the run's death is dropped.
func Load(directory string) (Run, error) {
	file, err := os.Open(filepath.Join(directory, File))
	if err != nil {
		return Run{}, err
	}
	defer file.Close()
	run, err := Decode(file)
	if run.Header.ID == "" {
		run.Header.ID = filepath.Base(directory)
	}
	return run, err
}

// Decode accepts a trace stream without assuming a local run directory.
func Decode(input io.Reader) (Run, error) {
	var run Run
	reader := bufio.NewReaderSize(input, 1<<16)
	for {
		line, err := reader.ReadBytes('\n')
		if len(line) > 0 && line[len(line)-1] == '\n' {
			var event Event
			if json.Unmarshal(line, &event) == nil {
				if event.Kind == KindTask && event.Result == nil || event.Kind == KindPressure && event.Pressure == nil {
					return Run{}, fmt.Errorf("missing %s event data", event.Kind)
				}
				run.add(event)
			}
		}
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return Run{}, err
		}
	}
	return run, nil
}

func (run *Run) add(event Event) {
	switch event.Kind {
	case KindRun:
		if event.Run != nil {
			run.Header = *event.Run
		}
		return
	case KindFinish:
		run.Finished, run.State = true, event.State
	}
	run.End = max(run.End, event.At)
	run.Events = append(run.Events, event)
}
