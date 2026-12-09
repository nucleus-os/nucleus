package skiasdk

import (
	"archive/zip"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
)

func TestSkiaBundleIsStableAcrossInputTimestamps(t *testing.T) {
	root := t.TempDir()
	headers := filepath.Join(root, "headers")
	if err := os.MkdirAll(filepath.Join(headers, "src"), 0700); err != nil {
		t.Fatal(err)
	}
	header := filepath.Join(headers, "src", "skia.h")
	library := filepath.Join(root, "skia.a")
	for _, file := range []string{header, library} {
		if err := os.WriteFile(file, []byte("fixture"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	const triple = "x86_64-unknown-linux-gnu"
	output := filepath.Join(root, "bundle.zip")
	libraries := map[string]string{triple: library}
	first, err := AssembleLinuxSkia(headers, libraries, output)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(library, time.Now(), time.Now()); err != nil {
		t.Fatal(err)
	}
	second, err := AssembleLinuxSkia(headers, libraries, output)
	if err != nil || first != second {
		t.Fatalf("repacked bundle %s != %s (%v)", first, second, err)
	}
	archive, err := zip.OpenReader(output)
	if err != nil {
		t.Fatal(err)
	}
	defer archive.Close()
	for _, name := range []string{"include/src/skia.h", triple + "/libNucleusSkia.a", "info.json"} {
		file, err := archive.Open(sdklayout.LinuxSkiaBundle + "/" + name)
		if err != nil {
			t.Fatal(err)
		}
		file.Close()
	}
}
