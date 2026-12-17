package skiainclude

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func TestFlagsNameOnlyTheDirectoriesThePrebuiltCarries(t *testing.T) {
	tree := t.TempDir()
	root := filepath.Join(tree, "include", "skia")
	for _, directory := range []string{"src", "third_party/externals/vulkanmemoryallocator/include", ICU} {
		if err := os.MkdirAll(filepath.Join(root, directory), 0755); err != nil {
			t.Fatal(err)
		}
	}
	want := []string{
		"-Xcc", "-isystem", "-Xcc", root,
		"-Xcc", "-isystem", "-Xcc", filepath.Join(root, "src"),
		"-Xcc", "-isystem", "-Xcc", filepath.Join(root, "third_party/externals/vulkanmemoryallocator/include"),
		"-Xcc", "-isystem", "-Xcc", filepath.Join(root, "third_party/externals/icu/source/common"),
	}
	if got := Flags(tree); !slices.Equal(got, want) {
		t.Fatalf("Flags = %q, want %q", got, want)
	}
}
