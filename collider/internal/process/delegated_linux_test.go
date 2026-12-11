package process

import (
	"errors"
	"os/exec"
	"strings"
	"testing"
)

// A delegated command runs in a delegated unit of the user's manager with
// exactly its own environment and directory, and reports its exit status.
// Hosts without a user manager skip it; CI runs one.
func TestDelegatedCommandRunsInADelegatedUnitWithItsOwnEnvironment(t *testing.T) {
	if err := exec.Command("systemctl", "--user", "is-system-running").Run(); err != nil {
		var exit *exec.ExitError
		if !errors.As(err, &exit) {
			t.Skipf("no user manager: %v", err)
		}
	}
	directory := t.TempDir()
	command := Command{
		Path:      "/bin/sh",
		Args:      []string{"-c", `printf 'foo=%s display=%s pwd=%s\n' "$FOO" "${WAYLAND_DISPLAY-unset}" "$PWD"; cat /proc/self/cgroup; exit 7`},
		Dir:       directory,
		Env:       []string{"FOO=a b$x", "PATH=/usr/bin:/bin"},
		Delegated: true,
	}
	cmd := command.Exec()
	output, err := cmd.Output()
	var exit *exec.ExitError
	if !errors.As(err, &exit) || exit.ExitCode() != 7 {
		t.Fatalf("exit: %v\n%s", err, output)
	}
	text := string(output)
	if !strings.Contains(text, "foo=a b$x display=unset pwd="+directory+"\n") {
		t.Fatalf("environment or directory:\n%s", text)
	}
	if !strings.Contains(text, "0::/user.slice/") || !strings.Contains(text, ".service\n") {
		t.Fatalf("not in a service of the user's manager:\n%s", text)
	}
}
