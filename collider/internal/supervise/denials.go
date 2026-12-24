package supervise

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"regexp"
	"slices"
	"strings"
	"time"
)

// report returns a name no other command's denials carry: the kernel's log
// holds every profile's, of this run and of every other on the machine.
func report() string {
	var random [8]byte
	_, _ = rand.Read(random[:])
	return "collider-" + hex.EncodeToString(random[:])
}

// denial is one line of the kernel's log: a process, the operation its
// profile refused and what it named. The log folds a repeated denial into
// a count of duplicates.
var denial = regexp.MustCompile(`^(?:\d+ duplicate reports? for )?Sandbox: (.+)\(\d+\) deny\(\d+\) (\S+) (.*)$`)

// denials returns what the kernel denied the command that carries report
// since it started: each operation and its path or service once, with the
// programs that asked, sorted. The unified log keeps the reports, subject
// to account permissions. A log that cannot be read denies nothing here: the
// command's own failure stands.
//
// The kernel reports a denial to the log after the refused call returns,
// so a command that fails on its first refusal can end before the log
// holds the report. A read that finds nothing is repeated over the waits
// below, which only a command that failed for another reason spends whole.
func (runner Runner) denials(ctx context.Context, report string, since time.Time) []string {
	// The log matches a start time to the second.
	start := since.Add(-time.Second).Format("2006-01-02 15:04:05")
	for _, wait := range denialWaits {
		select {
		case <-ctx.Done():
			return nil
		case <-time.After(wait):
		}
		var output []byte
		var err error
		if runner.sandboxLog != "" {
			output, err = os.ReadFile(runner.sandboxLog)
		} else {
			output, err = exec.CommandContext(ctx, "/usr/bin/log", "show", "--style", "ndjson", "--start", start,
				"--predicate", fmt.Sprintf(`sender == "Sandbox" AND eventMessage CONTAINS %q`, report)).Output()
		}
		if err != nil {
			return nil
		}
		if found := parseDenials(output, report); len(found) > 0 {
			return found
		}
	}
	return nil
}

// denialWaits are the pauses before each read of the log.
var denialWaits = []time.Duration{0, 100 * time.Millisecond, 200 * time.Millisecond, 400 * time.Millisecond, 800 * time.Millisecond, 1600 * time.Millisecond}

// parseDenials reads the log's records, one JSON object a line.
func parseDenials(records []byte, report string) []string {
	asked := map[string][]string{}
	lines := bufio.NewScanner(bytes.NewReader(records))
	lines.Buffer(nil, 16<<20)
	for lines.Scan() {
		var record struct {
			Message string `json:"eventMessage"`
		}
		if json.Unmarshal(lines.Bytes(), &record) != nil {
			continue
		}
		// The report follows the denial on a line of its own.
		message, tag, _ := strings.Cut(record.Message, "\n")
		if strings.TrimSpace(tag) != report {
			continue
		}
		if match := denial.FindStringSubmatch(message); match != nil {
			what := match[2] + " " + match[3]
			if !slices.Contains(asked[what], match[1]) {
				asked[what] = append(asked[what], match[1])
			}
		}
	}
	var found []string
	for what, programs := range asked {
		slices.Sort(programs)
		found = append(found, fmt.Sprintf("%s (%s)", what, strings.Join(programs, ", ")))
	}
	slices.Sort(found)
	return found
}
