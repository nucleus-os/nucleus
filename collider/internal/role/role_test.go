package role

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestAndroidNDKRequiresTheDeclaredRevision(t *testing.T) {
	var baseline Baseline
	baseline.Linux.AndroidNDK = "30.0.16248370"
	root := t.TempDir()
	t.Setenv("ANDROID_NDK_LATEST_HOME", root)
	write := func(revision string) {
		t.Helper()
		body := "Pkg.Desc = Android NDK\nPkg.Revision = " + revision + "\n"
		if err := os.WriteFile(filepath.Join(root, "source.properties"), []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
	}
	write("30.0.16248370")
	if found, err := baseline.AndroidNDK(); err != nil || found != root {
		t.Fatalf("AndroidNDK() = %q, %v; want %q", found, err, root)
	}
	write("29.0.14206865")
	if _, err := baseline.AndroidNDK(); err == nil || !strings.Contains(err.Error(), "29.0.14206865") {
		t.Fatalf("a different NDK revision was accepted: %v", err)
	}
	t.Setenv("ANDROID_NDK_LATEST_HOME", "")
	if _, err := baseline.AndroidNDK(); err == nil {
		t.Fatal("a host without ANDROID_NDK_LATEST_HOME was accepted")
	}
}
