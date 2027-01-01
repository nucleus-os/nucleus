package testlane

import (
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Two commands that run at once each claim the same name under /tmp and
// neither sees the other's, nor the host's; each still reads its own
// directory there.
func TestACommandWithItsOwnTemporaryClaimsNamesAlone(t *testing.T) {
	if _, err := exec.LookPath("bwrap"); err != nil {
		t.Skipf("no sandbox: %v", err)
	}
	host, err := os.CreateTemp("/tmp", ".collider-claim-*")
	if err != nil {
		t.Fatal(err)
	}
	defer os.Remove(host.Name())
	host.Close()
	directory, err := os.MkdirTemp("/tmp", "collider-directory-*")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(directory)
	if err := os.WriteFile(filepath.Join(directory, "input"), []byte("read\n"), 0600); err != nil {
		t.Fatal(err)
	}

	// The claim fails where the name exists: set -C refuses to overwrite.
	script := `set -C; echo mine > "$1" && cat input && ls -A /tmp | wc -l`
	for range 2 {
		command := process.Command{
			Path: "/bin/sh", Args: []string{"-c", script, "sh", host.Name()},
			Dir: directory, Isolated: true,
		}
		command.Mounts = testMounts(command)
		output, err := command.Exec().CombinedOutput()
		if err != nil {
			t.Fatalf("claim: %v\n%s", err, output)
		}
		// Its /tmp holds its claim and its directory, nothing of the host's.
		if got := strings.Fields(string(output)); len(got) != 2 || got[0] != "read" || got[1] != "2" {
			t.Fatalf("the command saw %q", output)
		}
	}
	if contents, err := os.ReadFile(host.Name()); err != nil || len(contents) != 0 {
		t.Fatalf("the host's file: %q, %v", contents, err)
	}
}

func TestASessionSuiteRunsOnEveryTestSeatAtOnce(t *testing.T) {
	run := task.Action{Name: "lane.Suite", After: []string{"before"}, Command: process.Command{Env: []string{"A=1"}}}
	names := map[string]bool{}
	seats := map[string]bool{}
	for _, seat := range acrossSeats(run, "/claims") {
		names[seat.Name] = true
		if !slices.Equal(seat.After, run.After) {
			t.Errorf("%s waits for %v, so the seats do not run at once", seat.Name, seat.After)
		}
		if len(seat.Command.Env) != 3 || seat.Command.Env[0] != "A=1" || seat.Command.Env[2] != "BITMEADOW_TEST_CLAIMS=/claims" {
			t.Errorf("%s runs with %v", seat.Name, seat.Command.Env)
		}
		seats[seat.Command.Env[1]] = true
	}
	if len(names) != testSeats || len(seats) != testSeats {
		t.Errorf("%d names and %d seats for %d seats", len(names), len(seats), testSeats)
	}
}
