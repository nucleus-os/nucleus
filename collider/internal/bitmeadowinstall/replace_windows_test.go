package bitmeadowinstall

import (
	"os"
	"path/filepath"
	"testing"

	"golang.org/x/sys/windows"
)

func TestWindowsReplacementKeepsWorkingExecutable(t *testing.T) {
	dir := t.TempDir()
	current := filepath.Join(dir, "bitmeadow.exe")
	staged := filepath.Join(dir, "staged.exe")
	for path, data := range map[string]string{current: "installed", staged: "verified"} {
		if err := os.WriteFile(path, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
	}
	want := func(path, contents string) {
		t.Helper()
		got, err := os.ReadFile(path)
		if err != nil || string(got) != contents {
			t.Fatalf("%s: got %q, %v; want %q", path, got, err, contents)
		}
	}

	// Simulate a reader that does not grant delete sharing. A failed
	// activation must leave the original at its public path.
	name, err := windows.UTF16PtrFromString(current)
	if err != nil {
		t.Fatal(err)
	}
	reader, err := windows.CreateFile(name, windows.GENERIC_READ, windows.FILE_SHARE_READ, nil, windows.OPEN_EXISTING, 0, 0)
	if err != nil {
		t.Fatal(err)
	}
	err = replace(staged, current)
	windows.CloseHandle(reader)
	if err == nil {
		t.Fatal("replaced an executable held without delete sharing")
	}
	want(current, "installed")
	want(staged, "verified")

	if err := replace(staged, current); err != nil {
		t.Fatal(err)
	}
	want(current, "verified")
	want(current+".previous", "installed")
}
