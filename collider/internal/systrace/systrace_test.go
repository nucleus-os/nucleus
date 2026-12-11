package systrace

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
)

// Sums must produce exactly what the installers under tools/ record with
// sha256sum, or every installation reads as out of date.
func TestSumsMatchTheInstallersRecord(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("the installers run on Linux, with GNU find")
	}
	directory := t.TempDir()
	for name, content := range map[string]string{"install": "#!/bin/sh\n", "b.service": "[Unit]\n", "A.conf": "x"} {
		if err := os.WriteFile(filepath.Join(directory, name), []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Mkdir(filepath.Join(directory, "nested"), 0o755); err != nil {
		t.Fatal(err)
	}
	installer := exec.Command("bash", "-c", `set -o pipefail; cd "$1" && LC_ALL=C find . -maxdepth 1 -type f -printf '%f\n' | LC_ALL=C sort | xargs sha256sum`, "sums", directory)
	recorded, err := installer.Output()
	if err != nil {
		t.Skipf("the installers' pipeline is unavailable: %v", err)
	}
	sums, err := Sums(directory)
	if err != nil {
		t.Fatal(err)
	}
	if sums != string(recorded) {
		t.Fatalf("Sums wrote\n%s\nthe installer records\n%s", sums, recorded)
	}
}
