package archive

import (
	"archive/zip"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

// zipped is one member of a fixture zip archive. A link's content is its
// target.
type zipped struct {
	name, content string
	mode          fs.FileMode
}

func writeZip(t *testing.T, members ...zipped) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "archive.zip")
	file, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	archive := zip.NewWriter(file)
	for _, member := range members {
		header := &zip.FileHeader{Name: member.name, Method: zip.Deflate}
		header.SetMode(member.mode)
		writer, err := archive.CreateHeader(header)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := writer.Write([]byte(member.content)); err != nil {
			t.Fatal(err)
		}
	}
	if err := archive.Close(); err != nil {
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestUnzipKeepsFilesTheirExecutableBitAndLinks(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Windows records neither executable bits nor links")
	}
	archive := writeZip(t,
		zipped{name: "tool/", mode: fs.ModeDir | 0700},
		zipped{name: "tool/bin/run", content: "#!/bin/sh\n", mode: 0750},
		zipped{name: "tool/share/notes", content: "notes", mode: 0600},
		zipped{name: "tool/bin/alias", content: "run", mode: fs.ModeSymlink | 0777},
	)
	destination := filepath.Join(t.TempDir(), "out")
	if err := Unzip(archive, destination); err != nil {
		t.Fatal(err)
	}
	// A tree records an executable bit and nothing else of a mode, so two
	// archives that differ only in their owners' permissions extract alike.
	for path, mode := range map[string]fs.FileMode{"tool/bin/run": 0755, "tool/share/notes": 0644} {
		info, err := os.Stat(filepath.Join(destination, path))
		if err != nil || info.Mode().Perm() != mode {
			t.Fatalf("%s: %v, mode %v", path, err, info.Mode())
		}
	}
	if target, err := os.Readlink(filepath.Join(destination, "tool/bin/alias")); err != nil || target != "run" {
		t.Fatalf("link reads %q: %v", target, err)
	}
	if data, err := os.ReadFile(filepath.Join(destination, "tool/bin/alias")); err != nil || string(data) != "#!/bin/sh\n" {
		t.Fatalf("the link leads to %q: %v", data, err)
	}
}

func TestUnzipRefusesAMemberOutsideItsDestination(t *testing.T) {
	for name, archive := range map[string]string{
		"by its name": writeZip(t, zipped{name: "../escaped", content: "outside", mode: 0644}),
		"through a link": writeZip(t,
			zipped{name: "out", content: "..", mode: fs.ModeSymlink | 0777},
			zipped{name: "out/escaped", content: "outside", mode: 0644}),
	} {
		parent := t.TempDir()
		if err := Unzip(archive, filepath.Join(parent, "out")); err == nil {
			t.Errorf("extracted a member that leaves the destination %s", name)
		}
		if _, err := os.Stat(filepath.Join(parent, "escaped")); !os.IsNotExist(err) {
			t.Errorf("a member was written outside the destination %s: %v", name, err)
		}
	}
}
