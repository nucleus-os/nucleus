package skiasdk

import (
	"bytes"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

func TestTheXCFrameworkColliderWritesIsTheOneXcodeWrites(t *testing.T) {
	directory := t.TempDir()
	run := func(name string, args ...string) {
		t.Helper()
		command := exec.Command(name, args...)
		command.Dir = directory
		if output, err := command.CombinedOutput(); err != nil {
			t.Fatalf("%s: %v\n%s", name, err, output)
		}
	}
	headers := filepath.Join(directory, "headers")
	if err := os.MkdirAll(filepath.Join(headers, "include", "core"), 0755); err != nil {
		t.Fatal(err)
	}
	for path, text := range map[string]string{
		"unit.c":                         "int unit(void) { return 0; }\n",
		"headers/include/unit.h":         "int unit(void);\n",
		"headers/include/core/nested.h":  "#include \"../unit.h\"\n",
		"headers/include/core/table.inc": "0,\n",
	} {
		if err := os.WriteFile(filepath.Join(directory, filepath.FromSlash(path)), []byte(text), 0644); err != nil {
			t.Fatal(err)
		}
	}
	library := filepath.Join(directory, "libNucleusSkia.a")
	run("/usr/bin/xcrun", "clang", "-arch", "arm64", "-c", "unit.c", "-o", "unit.o")
	run("/usr/bin/xcrun", "libtool", "-static", "-o", library, "unit.o")

	theirs, ours := filepath.Join(directory, "xcode", "NucleusSkia.xcframework"), filepath.Join(directory, "collider", "NucleusSkia.xcframework")
	run("/usr/bin/xcodebuild", "-create-xcframework", "-library", library, "-headers", headers, "-output", theirs)
	if err := writeXCFramework(ours, library, headers); err != nil {
		t.Fatal(err)
	}

	files := func(root string) map[string][]byte {
		found := map[string][]byte{}
		err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
			if err != nil || entry.IsDir() {
				return err
			}
			relative, err := filepath.Rel(root, path)
			if err != nil {
				return err
			}
			found[relative], err = os.ReadFile(path)
			return err
		})
		if err != nil {
			t.Fatal(err)
		}
		return found
	}
	expected, written := files(theirs), files(ours)
	for path, data := range expected {
		if !bytes.Equal(written[path], data) {
			t.Errorf("%s differs from Xcode's:\n%s\nXcode wrote:\n%s", path, written[path], data)
		}
	}
	for path := range written {
		if _, ok := expected[path]; !ok {
			t.Errorf("Xcode writes no %s", path)
		}
	}
}
