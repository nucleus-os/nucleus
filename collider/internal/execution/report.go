package execution

import (
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"

	"golang.org/x/term"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

// Report shows a run on the console. Every action's output goes to its log
// in the run directory as it arrives. On GitHub Actions that is a collapsed group named for the
// action, its outcome, and its duration, holding the action's output (the end
// of it, for a long success), with an error annotation for a failure and for
// each compiler error it printed. Locally, diagnostics stream immediately
// and a failure without diagnostics prints the end of its log. Foreground
// actions own the console until they finish.
type Report struct {
	Output  io.Writer
	Actions bool
	Secrets []string
	// Workspace roots the paths of compiler annotations.
	Workspace string

	mu          sync.Mutex
	terminal    *os.File
	started     map[string]time.Time
	buffered    map[string][]string
	issues      map[string]map[string]bool
	statusShown bool
	foreground  string
	// deferred holds what finished while a foreground action owned the
	// console, shown once it lets go.
	deferred []string
	// stopToken suspends workflow commands while an action's output is
	// shown, so a child process cannot issue them.
	stopToken string
	// failures keeps the end of each failed action's output.
	failures map[string][]string
}

// Lines of a successful action shown on Actions, and of a failure kept for
// the run's summary; the run directory holds every line.
const (
	shownLines  = 200
	failedLines = 60
	annotations = 10
)

func NewReport(output io.Writer, actions bool) *Report {
	report := &Report{Output: output, Actions: actions}
	if terminal, ok := output.(*os.File); ok && !actions && term.IsTerminal(int(terminal.Fd())) {
		report.terminal = terminal
	}
	for _, entry := range os.Environ() {
		key, value, _ := strings.Cut(entry, "=")
		key = strings.ToUpper(key)
		if value != "" && (strings.HasSuffix(key, "_TOKEN") ||
			strings.HasSuffix(key, "_SECRET") ||
			strings.HasSuffix(key, "_PASSWORD") ||
			strings.HasSuffix(key, "_KEY")) {
			report.Secrets = append(report.Secrets, value)
		}
	}
	return report
}

func (report *Report) scrub(value string) string {
	for _, secret := range report.Secrets {
		if secret != "" {
			value = strings.ReplaceAll(value, secret, "[redacted]")
		}
	}
	return value
}

// Redact prepares a string for a record that leaves the machine: it removes
// secrets, names the checkout "." and the user's home "~", so a record holds
// no credential and no host-specific path.
func (report *Report) Redact(value string) string {
	value = report.scrub(value)
	if report.Workspace != "" {
		value = strings.ReplaceAll(value, report.Workspace, ".")
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" && home != "/" {
		value = strings.ReplaceAll(value, home, "~")
	}
	return value
}

func (report *Report) start(task string, foreground bool) error {
	report.mu.Lock()
	defer report.mu.Unlock()
	if report.started == nil {
		report.started = make(map[string]time.Time)
	}
	report.started[task] = time.Now()
	if foreground {
		report.foreground = task
	}
	if report.terminal == nil && report.foreground == "" && (report.Actions || strings.HasPrefix(task, "test.")) {
		if _, err := fmt.Fprintf(report.writer(), "%s started\n", task); err != nil {
			return err
		}
	}
	return report.drawStatus()
}

// pulse names the running actions where no status line can.
func (report *Report) pulse() error {
	report.mu.Lock()
	defer report.mu.Unlock()
	if report.foreground != "" || len(report.started) == 0 {
		return nil
	}
	if report.terminal != nil {
		return report.drawStatus()
	}
	names := make([]string, 0, len(report.started))
	for name := range report.started {
		names = append(names, name)
	}
	slices.SortFunc(names, func(a, b string) int { return report.started[a].Compare(report.started[b]) })
	running := make([]string, len(names))
	for index, name := range names {
		running[index] = name + " " + time.Since(report.started[name]).Round(time.Second).String()
	}
	_, err := fmt.Fprintf(report.writer(), "running: %s\n", strings.Join(running, ", "))
	return err
}

// Failure is the end of the output of the first failed action whose name is
// task or starts with task followed by a dot.
func (report *Report) Failure(task string) (string, []string) {
	report.mu.Lock()
	defer report.mu.Unlock()
	names := make([]string, 0)
	for name := range report.failures {
		if name == task || strings.HasPrefix(name, task+".") {
			names = append(names, name)
		}
	}
	if len(names) == 0 {
		return "", nil
	}
	slices.Sort(names)
	return names[0], report.failures[names[0]]
}

func (report *Report) writer() io.Writer {
	if report.Output == nil {
		return io.Discard
	}
	return report.Output
}

func (report *Report) clearStatus() error {
	if !report.statusShown {
		return nil
	}
	report.statusShown = false
	_, err := io.WriteString(report.writer(), "\r\x1b[2K")
	return err
}

func (report *Report) drawStatus() error {
	if err := report.clearStatus(); err != nil {
		return err
	}
	if report.terminal == nil || report.foreground != "" || len(report.started) == 0 {
		return nil
	}
	width, _, err := term.GetSize(int(report.terminal.Fd()))
	if err != nil || width < 2 {
		return nil
	}
	names := make([]string, 0, len(report.started))
	for name := range report.started {
		names = append(names, name)
	}
	slices.Sort(names)
	first := names[0]
	status := fmt.Sprintf("%d running | %s %+q", len(names), time.Since(report.started[first]).Round(time.Second), first)
	// %+q renders the task name as ASCII, so a byte is one terminal column.
	if len(status) >= width {
		status = status[:width-1]
	}
	_, err = io.WriteString(report.writer(), status)
	report.statusShown = err == nil
	return err
}

func (report *Report) line(task, line string) error {
	// Strip control characters before showing a child's line.
	line = strings.Map(func(char rune) rune {
		if char < 32 && char != '\t' || char == 127 {
			return -1
		}
		return char
	}, line)
	report.mu.Lock()
	defer report.mu.Unlock()
	if task != report.foreground {
		if report.buffered == nil {
			report.buffered = make(map[string][]string)
		}
		lines := append(report.buffered[task], line)
		report.buffered[task] = lines
		if report.Actions {
			return nil
		}
		if len(lines) > failedLines {
			report.buffered[task] = lines[1:]
		}
		if isDiagnostic(line) {
			if report.issues == nil {
				report.issues = make(map[string]map[string]bool)
			}
			if report.issues[task] == nil {
				report.issues[task] = make(map[string]bool)
			}
			if !report.issues[task][line] {
				report.issues[task][line] = true
				return report.show(task + ": " + line + "\n")
			}
		}
		return nil
	}
	if err := report.clearStatus(); err != nil {
		return err
	}
	_, err := fmt.Fprintln(report.writer(), line)
	return err
}

// Notes returns a writer whose lines the console shows between actions' output,
// never inside it.
func (report *Report) Notes() io.Writer { return &notes{report: report} }

type notes struct {
	report  *Report
	mu      sync.Mutex
	pending []byte
}

func (writer *notes) Write(data []byte) (int, error) {
	writer.mu.Lock()
	defer writer.mu.Unlock()
	writer.pending = append(writer.pending, data...)
	for {
		line, rest, ended := bytes.Cut(writer.pending, []byte{'\n'})
		if !ended {
			return len(data), nil
		}
		if err := writer.report.note(string(line)); err != nil {
			return 0, err
		}
		writer.pending = rest
	}
}

func (report *Report) note(line string) error {
	report.mu.Lock()
	defer report.mu.Unlock()
	return report.show(report.scrub(line) + "\n")
}

// show writes sanitized text while the caller holds mu.
func (report *Report) show(line string) error {
	if report.foreground != "" {
		report.deferred = append(report.deferred, line)
		return nil
	}
	if err := report.clearStatus(); err != nil {
		return err
	}
	if _, err := io.WriteString(report.writer(), line); err != nil {
		return err
	}
	return report.drawStatus()
}

func (report *Report) finish(event Event) error {
	report.mu.Lock()
	defer report.mu.Unlock()
	started, ran := report.started[event.Task]
	lines := report.buffered[event.Task]
	delete(report.started, event.Task)
	delete(report.buffered, event.Task)
	if report.foreground == event.Task {
		report.foreground = ""
	}
	if event.State == "failed" {
		if report.failures == nil {
			report.failures = make(map[string][]string)
		}
		report.failures[event.Task] = lines[max(0, len(lines)-failedLines):]
	}
	rendered := report.render(event, started, ran, lines)
	delete(report.issues, event.Task)
	if report.foreground != "" {
		report.deferred = append(report.deferred, rendered)
		return nil
	}
	if err := report.clearStatus(); err != nil {
		return err
	}
	shown := append(report.deferred, rendered)
	report.deferred = nil
	for _, text := range shown {
		if _, err := io.WriteString(report.writer(), text); err != nil {
			return err
		}
	}
	return report.drawStatus()
}

// render is what the console shows for a finished action.
func (report *Report) render(event Event, started time.Time, ran bool, lines []string) string {
	heading := event.Task + " " + event.State
	if ran {
		heading += " in " + time.Since(started).Round(time.Millisecond).String()
	}
	if len(event.BlockedBy) > 0 {
		heading += " by " + strings.Join(event.BlockedBy, ", ")
	}
	var text strings.Builder
	if !report.Actions {
		if event.State == "passed" && !strings.HasPrefix(event.Task, "test.") {
			return ""
		}
		text.WriteString(heading + "\n")
		if event.State == "failed" {
			if len(report.issues[event.Task]) == 0 {
				for _, line := range lines[max(0, len(lines)-12):] {
					text.WriteString("  " + line + "\n")
				}
			}
			if event.Error != "" {
				text.WriteString("  " + event.Error + "\n")
			}
		}
		return text.String()
	}
	if report.stopToken == "" {
		token := make([]byte, 16)
		_, _ = rand.Read(token)
		report.stopToken = hex.EncodeToString(token)
	}
	text.WriteString("::group::" + escapeCommandData(heading) + "\n")
	shown := lines
	if event.State != "failed" && len(lines) > shownLines {
		shown = lines[len(lines)-shownLines:]
		fmt.Fprintf(&text, "[%d earlier lines are in the run's logs]\n", len(lines)-shownLines)
	}
	if len(shown) > 0 {
		text.WriteString("::stop-commands::" + report.stopToken + "\n")
		for _, line := range shown {
			text.WriteString(line + "\n")
		}
		text.WriteString("::" + report.stopToken + "::\n")
	}
	text.WriteString("::endgroup::\n")
	if event.State == "failed" {
		for _, diagnostic := range report.diagnostics(lines) {
			text.WriteString(diagnostic)
		}
		text.WriteString("::error title=" + escapeCommandProperty(event.Task) + "::" +
			escapeCommandData(event.Task+": "+event.Error) + "\n")
	}
	return text.String()
}

func isDiagnostic(line string) bool {
	return strings.Contains(line, "error: ") && (diagnostic.MatchString(line) ||
		strings.HasPrefix(line, "error: ") || strings.HasPrefix(line, "fatal error: ")) ||
		strings.HasPrefix(line, "✘ ") && strings.Contains(line, " recorded an issue") ||
		strings.HasPrefix(line, "*** Signal ")
}

// diagnostic matches a compiler error: path:line:column: error: message. A
// Windows path has a colon after its drive.
var diagnostic = regexp.MustCompile(`^((?:[A-Za-z]:[\\/])?[^\s:][^:]*):(\d+):(\d+): (?:fatal )?error: (.+)$`)

// diagnostics annotates the first distinct compiler errors in lines at their
// source, relative to the workspace.
func (report *Report) diagnostics(lines []string) []string {
	var out []string
	seen := make(map[string]bool)
	for _, line := range lines {
		match := diagnostic.FindStringSubmatch(line)
		if match == nil || seen[line] {
			continue
		}
		seen[line] = true
		file := match[1]
		if report.Workspace != "" {
			if relative, err := filepath.Rel(report.Workspace, file); err == nil && !strings.HasPrefix(relative, "..") {
				file = filepath.ToSlash(relative)
			}
		}
		out = append(out, "::error file="+escapeCommandProperty(file)+",line="+match[2]+",col="+match[3]+"::"+
			escapeCommandData(match[4])+"\n")
		if len(out) == annotations {
			break
		}
	}
	return out
}

// escapeCommandData escapes a workflow command's message.
func escapeCommandData(value string) string {
	return strings.NewReplacer("%", "%25", "\r", "%0D", "\n", "%0A").Replace(value)
}

// escapeCommandProperty escapes a workflow command's property value.
func escapeCommandProperty(value string) string {
	return strings.NewReplacer("%", "%25", "\r", "%0D", "\n", "%0A", ":", "%3A", ",", "%2C").Replace(value)
}

type taskOutput struct {
	trace     *trace.Recorder
	detail    trace.Event
	diagnosed bool
	report    *Report
	log       io.Writer
	task      string
	pending   []byte
	tooLarge  bool
}

const maxOutputLine = 1 << 20

func (output *taskOutput) Write(data []byte) (int, error) {
	size := len(data)
	for len(data) != 0 {
		line, rest, ended := bytes.Cut(data, []byte{'\n'})
		if !output.tooLarge {
			if len(output.pending)+len(line) > maxOutputLine {
				output.tooLarge = true
				output.pending = output.pending[:0]
			} else {
				output.pending = append(output.pending, line...)
			}
		}
		if ended {
			if err := output.flush(true); err != nil {
				return 0, err
			}
		}
		data = rest
	}
	return size, nil
}

func (output *taskOutput) flush(ended bool) error {
	if !ended && len(output.pending) == 0 && !output.tooLarge {
		return nil
	}
	line := output.report.scrub(string(output.pending))
	if output.tooLarge {
		line = "[omitted oversized output line]"
	}
	output.pending = output.pending[:0]
	output.tooLarge = false
	suffix := ""
	if ended {
		suffix = "\n"
	}
	if _, err := io.WriteString(output.log, line+suffix); err != nil {
		return err
	}
	if output.trace != nil {
		event := output.detail
		if !output.diagnosed && isDiagnostic(line) {
			output.diagnosed = true
			event.Kind = trace.KindDiagnostic
			output.trace.Emit(event)
		}
		if event.Class == "test" {
			if name, state := testEvent(line); state != "" {
				event.Kind, event.Test, event.State = trace.KindTest, name, state
				output.trace.Emit(event)
			}
		}
	}
	return output.report.line(output.task, line)
}

// Swift Testing reports a start per argument set but only one completion
// for the whole function. Never assign that duration to every argument.
func testEvent(line string) (string, string) {
	switch {
	case strings.HasPrefix(line, "[bitmeadow][info][vulkan-device] selected "):
		return "", "device"
	case strings.HasPrefix(line, "[bitmeadow][info][renderer] pipeline warm-up compiled "):
		return "", "warmup"
	case line == "◇ Test run started.":
		return "", "runner-start"
	case strings.HasPrefix(line, "✔ Test run with "), strings.HasPrefix(line, "✘ Test run with "), strings.HasPrefix(line, "━ Test run with "):
		return "", "runner-end"
	}
	if name, ok := strings.CutPrefix(line, "◇ Test "); ok {
		name, suffix, found := strings.Cut(name, " started")
		if !found || name == "run" {
			return "", ""
		}
		// Swift repeats each argument set separately for parameterized tests.
		if strings.HasPrefix(suffix, " (repetition ") {
			return name + suffix, "repeat"
		}
		if strings.HasPrefix(name, "case passing ") {
			return name, "case"
		}
		return name, "start"
	}
	for _, prefix := range []string{"✔ Test ", "✘ Test ", "━ Test "} {
		if body, ok := strings.CutPrefix(line, prefix); ok && !strings.HasPrefix(body, "run ") {
			for _, end := range []string{" passed after ", " failed after "} {
				if name, _, found := strings.Cut(body, end); found {
					name, _, _ = strings.Cut(name, " with ")
					return name, "end"
				}
			}
		}
	}
	return "", ""
}
