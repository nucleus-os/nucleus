package execution

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"strings"
	"sync"
)

type Report struct {
	Output  io.Writer
	Summary io.Writer
	Actions bool
	Secrets []string

	mu sync.Mutex
}

func NewReport(output, summary io.Writer, actions bool) *Report {
	report := &Report{Output: output, Summary: summary, Actions: actions}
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

func (report *Report) line(task, line string) error {
	if report.Output == nil {
		return nil
	}
	report.mu.Lock()
	defer report.mu.Unlock()
	// Every child line starts with Collider's prefix. Strip control bytes so
	// a child cannot move the cursor or synthesize a fresh workflow line.
	line = strings.Map(func(char rune) rune {
		if char < 32 && char != '\t' || char == 127 {
			return -1
		}
		return char
	}, line)
	_, err := fmt.Fprintf(report.Output, "[%q] %s\n", task, line)
	return err
}

func (report *Report) finish(event Event) error {
	if !report.Actions || event.State != "failed" || report.Output == nil {
		return report.line(event.Task, event.State)
	}
	report.mu.Lock()
	defer report.mu.Unlock()
	message := strings.NewReplacer("%", "%25", "\r", "%0D", "\n", "%0A").
		Replace(event.Task + ": " + event.Error)
	_, err := fmt.Fprintf(report.Output, "::group::Failed task %q\n::error::%s\n::endgroup::\n", event.Task, message)
	return err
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
