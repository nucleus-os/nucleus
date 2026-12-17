package process

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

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
// and the tools the script runs. Everything else of it must stay out.
func TestRootShowsItsTreesAndBindsAndNothingElseOfTheHost(t *testing.T) {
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

	script := strings.Join([]string{
		"cat /usr/include/fixture/lower.h; echo",
		"cat /usr/include/fixture/shared.h; echo",
		"cat /etc/fixture.conf; echo",
		"cat input.txt; echo",
		"id -u; id -g; pwd",
		"echo result > work/output && echo scratch > /scratch/file && echo home > $HOME/file && echo temporary > /tmp/file && echo wrote",
		// The network interfaces the kernel shows: the loopback alone.
		"while read -r name rest; do case $name in *:) echo ${name%:};; esac; done < /proc/net/dev",
		"test -e " + hidden + " && echo host directory visible",
		"test -e /sys/class && echo host devices visible",
		"(echo changed > /usr/include/fixture/lower.h) 2>/dev/null && echo tree writable",
		"(echo changed > input.txt) 2>/dev/null && echo source writable",
		"true",
	}, "\n")
	// A bind keeps its host path, so the command starts where the host
	// started it.
	command := Command{
		Path: "/bin/sh", Args: []string{"-c", script}, Dir: sources, Isolated: true,
		Env:    []string{"PATH=/usr/bin", "HOME=" + Home},
		Mounts: []Mount{{Target: "/scratch"}},
		Root: &Root{
			Trees: []string{"/", lower, upper},
			Binds: []Bind{{Source: sources, Target: sources}, {Source: work, Target: work, Writable: true}},
		},
	}
	output, err := command.Exec().CombinedOutput()
	if err != nil {
		t.Fatalf("%v\n%s", err, output)
	}
	want := "lower\nupper\nconfigured\ninput\n1000\n1000\n" + sources + "\nwrote\nlo"
	if got := strings.TrimSpace(string(output)); got != want {
		t.Fatalf("the root printed\n%s\nwant\n%s", got, want)
	}
	if content, err := os.ReadFile(filepath.Join(work, "output")); err != nil || string(content) != "result\n" {
		t.Fatalf("the writable bind holds %q, %v", content, err)
	}
	if content, _ := os.ReadFile(filepath.Join(lower, "usr/include/fixture/lower.h")); string(content) != "lower" {
		t.Fatalf("the tree's file now reads %q", content)
	}
}

// A root that lacks one of its trees starts nothing and names the tree:
// the host's files never stand in for it.
func TestRootNamesATreeItLacks(t *testing.T) {
	if _, err := exec.LookPath("bwrap"); err != nil {
		t.Skip("bubblewrap is not installed")
	}
	missing := filepath.Join(t.TempDir(), "evicted")
	for _, trees := range [][]string{{missing}, {"/", missing}} {
		command := Command{
			Path: "/bin/sh", Args: []string{"-c", "echo started"}, Isolated: true,
			Env:  []string{"PATH=/usr/bin"},
			Root: &Root{Trees: trees},
		}
		output, err := command.Exec().CombinedOutput()
		if err == nil || strings.Contains(string(output), "started") {
			t.Fatalf("a root of %v started its command: %s", trees, output)
		}
		if !strings.Contains(string(output), missing) {
			t.Fatalf("a root of %v failed without naming the tree: %s", trees, output)
		}
	}
}
