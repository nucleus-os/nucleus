package execution

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"slices"
	"time"

	"golang.org/x/term"
	"strings"
	"sync"
)

type Report struct {
	Output  io.Writer
	Summary io.Writer
	Actions bool
	Secrets []string

	mu          sync.Mutex
	terminal    *os.File
	active      map[string]time.Time
	statusShown bool
	foreground  string
}

func NewReport(output, summary io.Writer, actions bool) *Report {
	report := &Report{Output: output, Summary: summary, Actions: actions}
	if terminal, ok := output.(*os.File); ok && !actions && term.IsTerminal(int(terminal.Fd())) {
		report.terminal = terminal
		report.active = make(map[string]time.Time)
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

func (report *Report) start(task string, foreground bool) error {
	report.mu.Lock()
	defer report.mu.Unlock()
	if report.terminal == nil {
		_, err := fmt.Fprintf(report.writer(), "[%q] running\n", task)
		return err
	}
	report.active[task] = time.Now()
	if foreground {
		report.foreground = task
	}
	return report.drawStatus()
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
	if report.terminal == nil || report.foreground != "" || len(report.active) == 0 {
		return nil
	}
	width, _, err := term.GetSize(int(report.terminal.Fd()))
	if err != nil || width < 2 {
		return nil
	}
	names := make([]string, 0, len(report.active))
	for name := range report.active {
		names = append(names, name)
	}
	slices.Sort(names)
	first := names[0]
	status := fmt.Sprintf("%d running | %+q (%s)", len(names), first, time.Since(report.active[first]).Round(time.Second))
	// %+q renders the task name as ASCII, so a byte is one terminal column.
	if len(status) >= width {
		status = status[:width-1]
	}
	_, err = io.WriteString(report.writer(), status)
	report.statusShown = err == nil
	return err
}

func (report *Report) line(task, line string) error {
	report.mu.Lock()
	defer report.mu.Unlock()
	if err := report.clearStatus(); err != nil {
		return err
	}
	// Prefix every child line and strip control characters before displaying it.
	line = strings.Map(func(char rune) rune {
		if char < 32 && char != '\t' || char == 127 {
			return -1
		}
		return char
	}, line)
	if _, err := fmt.Fprintf(report.writer(), "[%q] %s\n", task, line); err != nil {
		return err
	}
	return report.drawStatus()
}

func (report *Report) finish(event Event) error {
	report.mu.Lock()
	defer report.mu.Unlock()
	delete(report.active, event.Task)
	if report.foreground == event.Task {
		report.foreground = ""
	}
	if report.foreground != "" {
		return nil
	}
	if err := report.clearStatus(); err != nil {
		return err
	}
	if report.Actions && event.State == "failed" {
		message := strings.NewReplacer("%", "%25", "\r", "%0D", "\n", "%0A").
			Replace(event.Task + ": " + event.Error)
		_, err := fmt.Fprintf(report.writer(), "::group::Failed task %q\n::error::%s\n::endgroup::\n", event.Task, message)
		return err
	}
	if _, err := fmt.Fprintf(report.writer(), "[%q] %s\n", event.Task, event.State); err != nil {
		return err
	}
	return report.drawStatus()
}

func (report *Report) summarize(summary Summary, runID string) error {
	if report.Summary == nil {
		return nil
	}
	_, err := fmt.Fprintf(report.Summary, "### Collider run %s\n\nState: %s\n\n", runID, summary.State)
	if err != nil {
		return err
	}
	for _, event := range summary.Results {
		if _, err := fmt.Fprintf(report.Summary, "- %q: %s\n", event.Task, event.State); err != nil {
			return err
		}
	}
	return nil
}

type taskOutput struct {
	report   *Report
	log      io.Writer
	task     string
	pending  []byte
	tooLarge bool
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
	return output.report.line(output.task, line)
}
