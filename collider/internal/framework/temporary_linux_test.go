package framework

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/process"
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
