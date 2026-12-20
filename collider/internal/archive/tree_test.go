package archive

import (
	"archive/tar"
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"errors"
	"fmt"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func TestWriteIsDeterministicAndRoundTrips(t *testing.T) {
	root := t.TempDir()
	tree := filepath.Join(root, "tree")
	for name, mode := range map[string]os.FileMode{"a/tool": 0700, "a/b/data.txt": 0600} {
		path := filepath.Join(tree, name)
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(name), mode); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink("b/data.txt", filepath.Join(tree, "a", "link")); err != nil {
		t.Fatal(err)
	}
	first, second := filepath.Join(root, "first.tar"), filepath.Join(root, "second.tar")
	if err := Write(tree, first); err != nil {
		t.Fatal(err)
	}
	later := time.Now().Add(time.Hour)
	if err := os.Chtimes(filepath.Join(tree, "a", "tool"), later, later); err != nil {
		t.Fatal(err)
	}
	if err := Write(tree, second); err != nil {
		t.Fatal(err)
	}
	left, _ := os.ReadFile(first)
	right, _ := os.ReadFile(second)
	if !bytes.Equal(left, right) {
		t.Fatal("archive bytes depend on modification times")
	}

	restored := filepath.Join(root, "restored")
	if err := Extract(first, restored); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(filepath.Join(restored, "a", "tool"))
	if err != nil || (info.Mode().Perm() != 0755 && runtime.GOOS != "windows") {
		t.Fatalf("executable bit not restored: %v %v", info, err)
	}
	if target, err := os.Readlink(filepath.Join(restored, "a", "link")); err != nil || filepath.ToSlash(target) != "b/data.txt" {
		t.Fatalf("symlink not restored: %q %v", target, err)
	}
}

// A tool that reads a file's time, as a linker does into a debug map and a
// compiler does to validate a cached module, reads the same time wherever
// and whenever one archive is extracted, and another once the archive
// changes, even for the entries that did not.
func TestExtractGivesEveryEntryATimeTheArchiveChooses(t *testing.T) {
	root := t.TempDir()
	tree := filepath.Join(root, "tree")
	if err := os.MkdirAll(filepath.Join(tree, "include"), 0755); err != nil {
		t.Fatal(err)
	}
	header, unchanged := filepath.Join(tree, "include", "value.h"), filepath.Join(tree, "include", "module.modulemap")
	for path, content := range map[string]string{header: "#define VALUE 1\n", unchanged: "module Value {}\n"} {
		if err := os.WriteFile(path, []byte(content), 0644); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink("include/value.h", filepath.Join(tree, "link")); err != nil {
		t.Fatal(err)
	}
	times := func(name string) map[string]time.Time {
		t.Helper()
		archive, restored := filepath.Join(root, name+".tar"), filepath.Join(root, name)
		if err := Write(tree, archive); err != nil {
			t.Fatal(err)
		}
		if err := Extract(archive, restored); err != nil {
			t.Fatal(err)
		}
		found := map[string]time.Time{}
		for _, entry := range []string{"include", "include/value.h", "include/module.modulemap", "link"} {
			info, err := os.Lstat(filepath.Join(restored, entry))
			if err != nil {
				t.Fatal(err)
			}
			found[entry] = info.ModTime()
		}
		return found
	}
	first := times("first")
	// The sources' own times do not reach the archive.
	later := time.Now().Add(time.Hour)
	if err := os.Chtimes(header, later, later); err != nil {
		t.Fatal(err)
	}
	second := times("second")
	started := time.Now().Add(-time.Hour)
	for entry, at := range first {
		if !at.Equal(first["include"]) || !at.Equal(second[entry]) {
			t.Errorf("%s was restored at %v, then at %v beside a directory at %v", entry, at, second[entry], first["include"])
		}
		if at.After(started) || at.Unix() == 0 {
			t.Errorf("%s was restored at %v, which is the clock's time or none", entry, at)
		}
	}
	// A change of the same size is one that only a time reveals to a cache
	// that compares times and sizes.
	if err := os.WriteFile(header, []byte("#define VALUE 2\n"), 0644); err != nil {
		t.Fatal(err)
	}
	for entry, at := range times("changed") {
		if at.Equal(first[entry]) {
			t.Errorf("%s kept the time %v after the archive changed", entry, at)
		}
	}
}

func TestSealLeavesATreeAsItsArchiveExtracts(t *testing.T) {
	root := t.TempDir()
	tree := filepath.Join(root, "tree")
	for name, mode := range map[string]os.FileMode{"bin/tool": 0700, "share/doc/notes.txt": 0600, "share/data": 0664} {
		path := filepath.Join(tree, name)
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(name), mode); err != nil {
			t.Fatal(err)
		}
		// WriteFile's mode passes through the process's mask.
		if err := os.Chmod(path, mode); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Mkdir(filepath.Join(tree, "empty"), 0555); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("../share/data", filepath.Join(tree, "bin", "link")); err != nil {
		t.Fatal(err)
	}
	archive, extracted := filepath.Join(root, "tree.tar"), filepath.Join(root, "extracted")
	if err := Write(tree, archive); err != nil {
		t.Fatal(err)
	}
	if err := Extract(archive, extracted); err != nil {
		t.Fatal(err)
	}
	archived, err := os.ReadFile(archive)
	if err != nil {
		t.Fatal(err)
	}
	sealed, err := Seal(tree)
	if err != nil {
		t.Fatal(err)
	}
	if want := fmt.Sprintf("sha256:%x", sha256.Sum256(archived)); sealed != want {
		t.Errorf("the sealed tree is %s, and its archive %s", sealed, want)
	}
	type entry struct {
		mode    fs.FileMode
		at      int64
		content string
	}
	entries := func(root string) map[string]entry {
		t.Helper()
		found := map[string]entry{}
		err := filepath.WalkDir(root, func(path string, walked fs.DirEntry, err error) error {
			if err != nil || path == root {
				return err
			}
			info, err := walked.Info()
			if err != nil {
				return err
			}
			held := entry{mode: info.Mode(), at: info.ModTime().UnixNano()}
			switch {
			case info.Mode()&fs.ModeSymlink != 0:
				held.content, err = os.Readlink(path)
			case info.Mode().IsRegular():
				var data []byte
				data, err = os.ReadFile(path)
				held.content = string(data)
			}
			relative, _ := filepath.Rel(root, path)
			found[relative] = held
			return err
		})
		if err != nil {
			t.Fatal(err)
		}
		return found
	}
	left, right := entries(tree), entries(extracted)
	if len(left) != 8 || !maps.Equal(left, right) {
		t.Errorf("the sealed tree holds\n%v\nand its extracted archive\n%v", left, right)
	}
}

func TestExtractRejectsEscapingSymlink(t *testing.T) {
	root := t.TempDir()
	tree := filepath.Join(root, "tree")
	if err := os.Mkdir(tree, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("../../outside", filepath.Join(tree, "escape")); err != nil {
		t.Fatal(err)
	}
	archive := filepath.Join(root, "tree.tar")
	if err := Write(tree, archive); err != nil {
		t.Fatal(err)
	}
	if err := Extract(archive, filepath.Join(root, "restored")); err == nil {
		t.Fatal("extracted a symlink that leaves the tree")
	}
}

// Each path and target here stays in the tree as text. Only following the
// links shows where the last entry leads.
func TestExtractFollowsLinksToFindWhatLeavesTheTree(t *testing.T) {
	link := func(name, target string) tar.Header {
		return tar.Header{Typeflag: tar.TypeSymlink, Name: name, Linkname: target}
	}
	directory := func(name string) tar.Header { return tar.Header{Typeflag: tar.TypeDir, Name: name, Mode: 0755} }
	file := tar.Header{Typeflag: tar.TypeReg, Name: "out/escaped", Mode: 0644}
	for name, test := range map[string]struct {
		entries []tar.Header
		refused bool
		// staysOnWindows marks a link whose text leads back into the tree.
		// Windows takes each ".." out of the text before it follows a link.
		staysOnWindows bool
	}{
		"a file through a link placed through a link": {[]tar.Header{
			directory("a/b"), link("a/b/up", "../.."), link("a/b/up/out", "../../.."), file}, true, false},
		"a link through a link": {[]tar.Header{
			directory("a/b"), link("a/b/up", "../.."), link("out", "a/b/up/../..")}, true, true},
		"a link whose way out comes after it": {[]tar.Header{
			directory("a/b"), link("out", "a/b/up/../.."), link("a/b/up", "../..")}, true, true},
		"links that stay": {[]tar.Header{
			directory("a/b"), link("a/b/up", "../.."), link("out", "a/b/up/a"), file, link("dangling", "a/none")}, false, false},
	} {
		t.Run(name, func(t *testing.T) {
			base := t.TempDir()
			path, destination := filepath.Join(base, "tree.tar"), filepath.Join(base, "p", "q", "restored")
			if err := os.MkdirAll(filepath.Dir(destination), 0755); err != nil {
				t.Fatal(err)
			}
			output, err := os.Create(path)
			if err != nil {
				t.Fatal(err)
			}
			writer := tar.NewWriter(output)
			for _, header := range test.entries {
				if err := writer.WriteHeader(&header); err != nil {
					t.Fatal(err)
				}
			}
			if err := errors.Join(writer.Close(), output.Close()); err != nil {
				t.Fatal(err)
			}
			stays := runtime.GOOS == "windows" && test.staysOnWindows
			if err := Extract(path, destination); (err != nil) != (test.refused && !stays) {
				t.Errorf("extracted with %v, want refused %t", err, test.refused && !stays)
			}
			if stays {
				within, err := os.Stat(filepath.Join(destination, "a"))
				if err != nil {
					t.Fatal(err)
				}
				if reached, err := os.Stat(filepath.Join(destination, "out")); err != nil || !os.SameFile(reached, within) {
					t.Errorf("the link leads to %v, %v and not to the tree's own directory", reached, err)
				}
			}
			err = filepath.WalkDir(base, func(path string, entry fs.DirEntry, err error) error {
				if err == nil && entry.Name() == "escaped" && !strings.HasPrefix(path, destination) {
					t.Errorf("wrote %s, outside %s", path, destination)
				}
				return err
			})
			if err != nil {
				t.Fatal(err)
			}
		})
	}
}

func TestWriteZipIsDeterministic(t *testing.T) {
	root := filepath.Join(t.TempDir(), "Bundle.xcframework")
	if err := os.MkdirAll(filepath.Join(root, "lib"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "lib", "tool"), []byte("#!/bin/sh\n"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("lib", filepath.Join(root, "Current")); err != nil {
		t.Fatal(err)
	}
	digests := make([][]byte, 2)
	for i := range digests {
		output := filepath.Join(t.TempDir(), "bundle.zip")
		if err := WriteZip(root, output); err != nil {
			t.Fatal(err)
		}
		data, err := os.ReadFile(output)
		if err != nil {
			t.Fatal(err)
		}
		digests[i] = data
		if i == 0 {
			if err := os.Chtimes(filepath.Join(root, "lib", "tool"), time.Now(), time.Unix(1, 0)); err != nil {
				t.Fatal(err)
			}
		}
	}
	if !bytes.Equal(digests[0], digests[1]) {
		t.Fatal("zip output depends on modification times")
	}
	reader, err := zip.NewReader(bytes.NewReader(digests[0]), int64(len(digests[0])))
	if err != nil {
		t.Fatal(err)
	}
	modes := map[string]fs.FileMode{}
	for _, file := range reader.File {
		modes[file.Name] = file.Mode()
	}
	if modes["Bundle.xcframework/lib/tool"] != 0755 && runtime.GOOS != "windows" || modes["Bundle.xcframework/Current"]&fs.ModeSymlink == 0 || !modes["Bundle.xcframework/"].IsDir() {
		t.Fatalf("unexpected entries %v", modes)
	}
}
