package supervise

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
)

func TestDenialsAreReadFromTheCommandsOwnReports(t *testing.T) {
	records := strings.Join([]string{
		`{"eventMessage":"Sandbox: cat(41) deny(1) file-read-data \/private\/etc\/hosts\ncollider-own","processID":0}`,
		`{"eventMessage":"3 duplicate reports for Sandbox: cat(41) deny(1) file-read-data \/private\/etc\/hosts\ncollider-own"}`,
		`{"eventMessage":"Sandbox: clang(42) deny(1) file-read-data \/private\/etc\/hosts\ncollider-own"}`,
		`{"eventMessage":"Sandbox: swift-frontend(43) deny(1) mach-lookup com.apple.fonts\ncollider-own"}`,
		`{"eventMessage":"Sandbox: cat(44) deny(1) file-read-data \/Users\/other\ncollider-another"}`,
		`{"eventMessage":"Sandbox: cat(45) deny(1) file-read-data \/Users\/untagged"}`,
		`not a record`,
	}, "\n")
	found := parseDenials([]byte(records), "collider-own")
	expected := []string{
		"file-read-data /private/etc/hosts (cat, clang)",
		"mach-lookup com.apple.fonts (swift-frontend)",
	}
	if !slices.Equal(found, expected) {
		t.Fatalf("read %q, expected %q", found, expected)
	}
}

func TestAFailureInsideAMacRootNamesWhatTheKernelDenied(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("a profile confines a macOS command")
	}
	host := filepath.Join(t.TempDir(), "host-only.h")
	if err := os.WriteFile(host, []byte("#define HOST 1\n"), 0644); err != nil {
		t.Fatal(err)
	}
	resolved, err := filepath.EvalSymlinks(host)
	if err != nil {
		t.Fatal(err)
	}
	runner := Runner{sandboxLog: os.Getenv("COLLIDER_TEST_SANDBOX_LOG")}
	var output bytes.Buffer
	// The package's directory, where the test runs, is none of the root's.
	command := process.Command{Path: "/bin/cat", Args: []string{host}, Dir: "/", Isolated: true, Root: &process.Root{}}
	if _, err := runner.Run(context.Background(), command, &output); err == nil {
		t.Fatalf("a file the root does not declare was read: %s", output.String())
	}
	if expected := "denied: file-read-data " + resolved + " (cat)"; !strings.Contains(output.String(), expected) {
		t.Fatalf("the failure does not name the denied path %q:\n%s", expected, output.String())
	}

	// A command that succeeds reports nothing, whatever it was refused.
	output.Reset()
	command = process.Command{Path: "/bin/sh", Args: []string{"-c", "cat " + host + " 2>/dev/null; true"}, Dir: "/", Isolated: true, Root: &process.Root{}}
	if _, err := runner.Run(context.Background(), command, &output); err != nil || output.Len() != 0 {
		t.Fatalf("a passing command wrote %q: %v", output.String(), err)
	}
}
