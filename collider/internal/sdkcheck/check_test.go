package sdkcheck

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
)

func TestCheckSnapshotHonorsPlatformFilter(t *testing.T) {
	root := t.TempDir()
	tree := filepath.Join(root, "tree")
	for _, name := range []string{"Package.swift", sdklayout.LinuxSkiaBundle + "/info.json"} {
		path := filepath.Join(tree, name)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte("{}"), 0644); err != nil {
			t.Fatal(err)
		}
	}
	snapshot := filepath.Join(root, "snapshot.tar")
	if err := archive.Write(tree, snapshot); err != nil {
		t.Fatal(err)
	}
	if _, err := CheckSnapshot(snapshot, []string{"linux"}); err != nil {
		t.Fatalf("linux-only check failed: %v", err)
	}
	if _, err := CheckSnapshot(snapshot, CheckPlatforms); err == nil {
		t.Fatal("the full check passed without the XCFramework")
	}
}
