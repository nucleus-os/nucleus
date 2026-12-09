package plan

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// The job summary lists each selected task and shows why a failure failed.
func TestSummaryListsTasksAndExplainsFailures(t *testing.T) {
	p := newPlanner(Options{}, role.Linux, role.Baseline{}, t.TempDir())
	key := strings.Repeat("ab", 32)
	p.results["skia"] = &Result{Task: "skia", State: StateHit, Key: key, Awaited: true}
	p.results["sdk"] = &Result{Task: "sdk", State: StateFailed, Key: key, Error: "sdk: exit status 1 <&>"}
	p.results["check"] = &Result{Task: "check", State: StateBlocked, Blocked: []string{"sdk"}}
	catalog := []task.Task{{Name: "skia"}, {Name: "sdk"}, {Name: "check"}, {Name: "unselected"}}
	path := filepath.Join(t.TempDir(), "summary.md")
	if err := p.appendSummary(path, catalog, map[string]bool{"skia": true, "sdk": true, "check": true}); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	summary := string(data)
	for _, want := range []string{
		"| `skia` | awaited | `abababababab` |",
		"| `sdk` | failed |",
		"| `check` | blocked by sdk |",
		"<code>sdk</code> failed",
		"sdk: exit status 1 &lt;&amp;&gt;",
	} {
		if !strings.Contains(summary, want) {
			t.Fatalf("summary lacks %q:\n%s", want, summary)
		}
	}
	if strings.Contains(summary, "unselected") {
		t.Fatalf("summary lists an unselected task:\n%s", summary)
	}
}

// Idle time counts only spans in which a task awaited another job while
// none of the job's own tasks executed.
func TestIdleTimeCountsOnlyWaitsWithNothingExecuting(t *testing.T) {
	var a activity
	a.change(1, 0) // a task executes
	a.change(0, 1) // another awaits while it executes: not idle
	time.Sleep(20 * time.Millisecond)
	a.change(-1, 0) // the executing task finishes: idle from here
	time.Sleep(30 * time.Millisecond)
	a.change(0, -1)
	time.Sleep(20 * time.Millisecond)
	if idle := a.idle(); idle < 30*time.Millisecond || idle > 45*time.Millisecond {
		t.Fatalf("idle %s, want the 30ms spent only awaiting", idle)
	}
}
