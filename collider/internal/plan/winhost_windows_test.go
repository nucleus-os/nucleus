package plan

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	system "golang.org/x/sys/windows"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/supervise"
)

// TestMain is Collider's main for a contained run: a Windows action starts
// through the executable that supervises it.
func TestMain(m *testing.M) {
	if len(os.Args) > 1 && os.Args[1] == process.ContainerArgument {
		status, err := process.RunContained(os.Args[2:])
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(127)
		}
		os.Exit(status)
	}
	os.Exit(m.Run())
}

// Once the host has answered, a container reads what is written to the
// checkout, however deep, and what the checkout held before.
func TestAContainedHostOpensTheCheckout(t *testing.T) {
	if system.NewLazySystemDLL("ntdll.dll").NewProc("wine_get_version").Find() == nil {
		t.Skip("Wine has no AppContainer")
	}
	workspace, own := t.TempDir(), t.TempDir()
	write := func(name string) string {
		path := filepath.Join(workspace, filepath.FromSlash(name))
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(name), 0644); err != nil {
			t.Fatal(err)
		}
		return path
	}
	before := write("before/held")
	if err := contained(t.Context(), workspace); err != nil {
		t.Fatal(err)
	}
	installed := os.Getenv("SystemRoot")
	for _, path := range []string{before, write("trees/one/include/deep/header")} {
		var output bytes.Buffer
		_, err := supervise.Runner{}.Run(t.Context(), process.Command{
			Path: filepath.Join(installed, "System32", "cmd.exe"), Args: []string{"/d", "/c", "type", path},
			Dir: own, Isolated: true, Root: new(process.Root).Read(workspace).Write(own),
			Env: []string{"SystemRoot=" + installed, "LOCALAPPDATA=" + own},
		}, &output)
		if relative, _ := filepath.Rel(workspace, path); err != nil || !strings.Contains(output.String(), filepath.ToSlash(relative)) {
			t.Errorf("a container reads %q of %s: %v", output.String(), relative, err)
		}
	}
}
