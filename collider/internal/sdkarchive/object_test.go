package sdkarchive

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func fake(name string, defined []string, undefined ...string) Object {
	o := Object{Name: name, Defined: map[string]bool{}, Undefined: undefined}
	for _, symbol := range defined {
		o.Defined[symbol] = true
	}
	return o
}

// The archive carries what an application can reach, and takes the first
// definition of a symbol, as a linker does.
func TestReachableFollowsReferences(t *testing.T) {
	roots := []Object{fake("root", []string{"held"}, "draw")}
	library := []Object{
		fake("draw", []string{"draw"}, "blend", "held"),
		fake("unused", []string{"unused"}, "other"),
		fake("blend", []string{"blend"}),
		fake("second", []string{"blend", "other"}),
		fake("shadowed", []string{"held"}),
	}
	var names []string
	for _, o := range Reachable(roots, library) {
		names = append(names, o.Name)
	}
	if want := []string{"draw", "blend"}; !slices.Equal(names, want) {
		t.Errorf("selected %v, want %v", names, want)
	}
}

// Only a strong C definition under another's name can clash with an
// application's.
func TestSharedNamesAreStrongCSymbols(t *testing.T) {
	o := fake("png", []string{"png_read", "_ZN5SkBmpC1Ev", "$s12Bitmeadow_Body1AV", "bitmeadow_draw", "OBJC_CLASS_$_View"})
	o.Defined["inline"] = false
	if got, want := SharedNames([]Object{o}), []string{"png_read"}; !slices.Equal(got, want) {
		t.Errorf("renames %v, want %v", got, want)
	}
}

func TestReadArchiveRefusesOtherFormats(t *testing.T) {
	path := filepath.Join(t.TempDir(), "lib.a")
	for _, contents := range []string{"", "!<thin>\n", "!<arch>\nshort", "!<arch>\n" + strings.Repeat(" ", 60)} {
		if err := os.WriteFile(path, []byte(contents), 0644); err != nil {
			t.Fatal(err)
		}
		if _, err := ReadArchive(path, func(name string, data []byte) (Object, error) { return Object{Name: name}, nil }); err == nil {
			t.Errorf("%q reads as an archive", contents)
		}
	}
}

func TestReadArchiveReadsLongBSDNames(t *testing.T) {
	member := func(name, body string) string {
		return fmt.Sprintf("%-16s%-12d%-6d%-6d%-8s%-10d`\n", name, 0, 0, 0, "100644", len(body)) + body
	}
	path := filepath.Join(t.TempDir(), "libpng.a")
	text := "!<arch>\n" + member("#1/20", "__.SYMDEF SORTED\x00\x00\x00\x00index!") + member("#1/8", "png.o\x00\x00\x00first") + "\n" + member("read.o", "second")
	if err := os.WriteFile(path, []byte(text), 0644); err != nil {
		t.Fatal(err)
	}
	var bodies []string
	members, err := ReadArchive(path, func(name string, data []byte) (Object, error) {
		bodies = append(bodies, string(data))
		return Object{Name: name}, nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"first", "second"}; !slices.Equal(bodies, want) || members[1].Name != "libpng-0001.o" {
		t.Errorf("read %q as %v", bodies, members)
	}
}
