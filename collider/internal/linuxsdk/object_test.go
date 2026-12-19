package linuxsdk

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func fake(name string, defined []string, undefined ...string) object {
	o := object{name: name, defined: map[string]bool{}, undefined: undefined}
	for _, symbol := range defined {
		o.defined[symbol] = true
	}
	return o
}

// The archive carries what an application can reach, and takes the first
// definition of a symbol, as a linker does.
func TestReachableFollowsReferences(t *testing.T) {
	roots := []object{fake("root", []string{"held"}, "draw")}
	library := []object{
		fake("draw", []string{"draw"}, "blend", "held"),
		fake("unused", []string{"unused"}, "other"),
		fake("blend", []string{"blend"}),
		fake("second", []string{"blend", "other"}),
		fake("shadowed", []string{"held"}),
	}
	var names []string
	for _, o := range reachable(roots, library) {
		names = append(names, o.name)
	}
	if want := []string{"draw", "blend"}; !slices.Equal(names, want) {
		t.Errorf("selected %v, want %v", names, want)
	}
}

// Only a strong C definition under another's name can clash with an
// application's.
func TestSharedNamesAreStrongCSymbols(t *testing.T) {
	o := fake("png", []string{"png_read", "_ZN5SkBmpC1Ev", "$s12Nucleus_Body1AV", "nucleus_draw"})
	o.defined["inline"] = false
	if got, want := sharedNames([]object{o}), []string{"png_read"}; !slices.Equal(got, want) {
		t.Errorf("renames %v, want %v", got, want)
	}
}

func TestReadArchiveRefusesOtherFormats(t *testing.T) {
	path := filepath.Join(t.TempDir(), "lib.a")
	for _, contents := range []string{"", "!<thin>\n", "!<arch>\nshort", "!<arch>\n" + strings.Repeat(" ", 60)} {
		if err := os.WriteFile(path, []byte(contents), 0644); err != nil {
			t.Fatal(err)
		}
		if _, err := readArchive(path); err == nil {
			t.Errorf("%q reads as an archive", contents)
		}
	}
}

// An application loads a system library only when it reaches it, so every
// stub is listed as needed only on use.
func TestScriptPutsTheArchiveBeforeItsSystemLibraries(t *testing.T) {
	text := script()
	if strings.Index(text, "-l"+code) > strings.Index(text, "AS_NEEDED") {
		t.Errorf("the script is %s", text)
	}
	for _, name := range systemLibraries {
		if !strings.Contains(text, " -l"+stubName(name)+" ") {
			t.Errorf("the script omits %s: %s", name, text)
		}
	}
}
