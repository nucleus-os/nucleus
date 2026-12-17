package environment

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// run starts a shell script in the sandbox and returns what it printed.
func run(t *testing.T, sandbox Sandbox, script string) (string, error) {
	t.Helper()
	arguments, err := sandbox.Command("/bin/sh", "-c", script)
	if err != nil {
		t.Fatal(err)
	}
	command := exec.Command("bwrap", arguments...)
	command.Env = []string{"PATH=/usr/bin"}
	output, err := command.CombinedOutput()
	return strings.TrimSpace(string(output)), err
}

func writeFile(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0644); err != nil {
		t.Fatal(err)
	}
}

// The host stands in for the lowest tree: its usr and etc supply the shell
// and the tools the scripts run. Everything else of it must stay out.
func TestSandboxShowsItsTreesAndBindsAndNothingElseOfTheHost(t *testing.T) {
	if _, err := exec.LookPath("bwrap"); err != nil {
		t.Skip("bubblewrap is not installed")
	}
	lower, upper := t.TempDir(), t.TempDir()
	writeFile(t, filepath.Join(lower, "usr/include/fixture/lower.h"), "lower")
	writeFile(t, filepath.Join(lower, "usr/include/fixture/shared.h"), "lower")
	writeFile(t, filepath.Join(upper, "usr/include/fixture/shared.h"), "upper")
	writeFile(t, filepath.Join(upper, "etc/fixture.conf"), "configured")
	sources, hidden := t.TempDir(), t.TempDir()
	// A writable directory inside a read-only one, as a task's own
	// directory is inside its checkout.
	work := filepath.Join(sources, "work")
	if err := os.Mkdir(work, 0755); err != nil {
		t.Fatal(err)
	}
	writeFile(t, filepath.Join(sources, "input.txt"), "input")
	writeFile(t, filepath.Join(hidden, "secret.h"), "host only")

	sandbox := Sandbox{
		Trees: []string{"/", lower, upper},
		Binds: []Bind{
			{Source: sources, Target: "/checkout"},
			{Source: work, Target: "/checkout/work", Writable: true},
		},
		Scratch:   []string{"/scratch"},
		Directory: "/checkout",
	}
	output, err := run(t, sandbox, strings.Join([]string{
		"cat /usr/include/fixture/lower.h; echo",
		"cat /usr/include/fixture/shared.h; echo",
		"cat /etc/fixture.conf; echo",
		"cat input.txt; echo",
		"id -u; id -g; pwd",
		"echo result > work/output && echo scratch > /scratch/file && echo home > $HOME/file && echo temporary > /tmp/file && echo wrote",
		// The network interfaces the kernel shows: the loopback alone.
		"while read -r name rest; do case $name in *:) echo ${name%:};; esac; done < /proc/net/dev",
		"test -e " + hidden + "/secret.h && echo host file visible",
		"test -e " + filepath.Dir(hidden) + " && echo host directory visible",
		"test -e /sys/class && echo host devices visible",
		"(echo changed > /usr/include/fixture/lower.h) 2>/dev/null && echo tree writable",
		"(echo changed > input.txt) 2>/dev/null && echo source writable",
		"true",
	}, "\n"))
	if err != nil {
		t.Fatalf("%v\n%s", err, output)
	}
	want := "lower\nupper\nconfigured\ninput\n1000\n1000\n/checkout\nwrote\nlo"
	if output != want {
		t.Fatalf("the sandbox printed\n%s\nwant\n%s", output, want)
	}
	if content, err := os.ReadFile(filepath.Join(work, "output")); err != nil || string(content) != "result\n" {
		t.Fatalf("the writable bind holds %q, %v", content, err)
	}
	if content, _ := os.ReadFile(filepath.Join(lower, "usr/include/fixture/lower.h")); string(content) != "lower" {
		t.Fatalf("the tree's file now reads %q", content)
	}
}

func TestSandboxNamesAMissingTreeOrBind(t *testing.T) {
	missing := filepath.Join(t.TempDir(), "absent")
	if _, err := (Sandbox{Trees: []string{missing}}).Command("true"); err == nil || !strings.Contains(err.Error(), missing) {
		t.Fatalf("a missing tree must be named, got %v", err)
	}
	if _, err := (Sandbox{}).Command("true"); err == nil {
		t.Fatal("a sandbox without a tree must be refused")
	}
	_, err := (Sandbox{Trees: []string{"/"}, Binds: []Bind{{Source: missing, Target: "/input"}}}).Command("true")
	if err == nil || !strings.Contains(err.Error(), missing) {
		t.Fatalf("a missing bind must be named, got %v", err)
	}
}
