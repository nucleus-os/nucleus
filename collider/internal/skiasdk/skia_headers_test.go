package skiasdk

import (
	"context"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/skiainclude"
)

// A consumer searches the top of the exported tree and, on macOS, nothing
// else of it. Skia's ICU headers include one another as unicode/NAME, so
// they are exported there, and a header of the platform's stays out.
func TestSkiaICUHeadersAreExportedAtTheTopOfTheTree(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("no Windows compiler is asked for its headers yet")
	}
	root := t.TempDir()
	skia := filepath.Join(root, "skia")
	platform := filepath.Join(root, "platform", "unicode", "utypes.h")
	canvas := filepath.Join(skia, "include", "core", "SkCanvas.h")
	character := filepath.Join(skia, filepath.FromSlash(skiainclude.ICU), "unicode", "uchar.h")
	types := filepath.Join(skia, filepath.FromSlash(skiainclude.ICU), "unicode", "utypes.h")
	bridge := filepath.Join(root, "bridge.cpp")
	for _, file := range []string{platform, canvas, character, types, bridge} {
		if err := os.MkdirAll(filepath.Dir(file), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(file, []byte(filepath.Base(file)), 0644); err != nil {
			t.Fatal(err)
		}
	}
	// The compiler's answer: a Make rule naming what the bridge included.
	rule := "bridge: " + bridge + " " + canvas + " \\\n " + character + " " + types + " " + platform + "\n"
	compile := func(ctx context.Context, args ...string) *exec.Cmd {
		return exec.CommandContext(ctx, "printf", "%s", rule)
	}
	destination := filepath.Join(root, "headers")
	if err := DiscoverSkiaHeaders(t.Context(), compile, nil, skia, destination, []string{bridge}, nil, io.Discard); err != nil {
		t.Fatal(err)
	}
	var exported []string
	err := filepath.WalkDir(destination, func(path string, entry os.DirEntry, err error) error {
		if err == nil && !entry.IsDir() {
			relative, _ := filepath.Rel(destination, path)
			exported = append(exported, filepath.ToSlash(relative))
		}
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"include/core/SkCanvas.h", "unicode/uchar.h", "unicode/utypes.h"}
	if !slices.Equal(exported, want) {
		t.Fatalf("exported %q, want %q", exported, want)
	}
}
