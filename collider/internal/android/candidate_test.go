package android

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestCandidatePreflight(t *testing.T) {
	root := t.TempDir()
	tree := filepath.Join(root, "native")
	aar := filepath.Join(root, "nucleus.aar")
	if err := os.MkdirAll(filepath.Join(tree, "Modules"), 0755); err != nil {
		t.Fatal(err)
	}
	write := func(path, data string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(data), 0644); err != nil {
			t.Fatal(err)
		}
	}
	write(aar, "release")
	for _, file := range []string{"libNucleus.a", "JNI.ld", "JNI.exports", bridgeSO, "Modules/Nucleus.swiftinterface"} {
		write(filepath.Join(tree, file), file)
	}
	sums, err := artifacts(tree, aar)
	if err != nil {
		t.Fatal(err)
	}
	r := requirements{ABI: "arm64-v8a", Swift: "swift-6.4.4-RELEASE", NDK: "30"}
	manifest, err := json.Marshal(candidate{r, sums})
	if err != nil {
		t.Fatal(err)
	}
	check := func(want requirements, message string) {
		t.Helper()
		err := verifyCandidate(manifest, want, tree, aar)
		if message == "" && err == nil {
			return
		}
		if err == nil || message == "" || !strings.Contains(err.Error(), message) {
			t.Fatalf("expected %q, got %v", message, err)
		}
	}
	check(r, "")
	other := r
	other.ABI = "x86_64"
	check(other, "missing ABI x86_64")
	other = r
	other.Swift = "swift-6.5"
	check(other, "Swift compiler mismatch")
	other = r
	other.NDK = "29"
	check(other, "Android toolchain mismatch")
	write(aar, "other release")
	check(r, "checksum mismatch for nucleus.aar")
	write(aar, "release")
	archive := filepath.Join(tree, "libNucleus.a")
	write(archive, "damaged")
	check(r, "checksum mismatch for arm64-v8a/libNucleus.a")
	if err := os.Remove(archive); err != nil {
		t.Fatal(err)
	}
	check(r, "missing ABI arm64-v8a file libNucleus.a")
}
