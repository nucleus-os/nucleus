package linuxsdk

import (
	"debug/elf"
	"fmt"
	"slices"
	"strings"
)

// systemLibraries are the system libraries the SDK calls, each with the
// Ubuntu package that holds it. A desktop has them installed. The README
// names the packages.
var systemLibraries = []string{"drm", "fontconfig", "gbm", "systemd", "vulkan", "wayland-client", "xkbcommon"}

// A stub stands for a system library at link time, so that an application
// developer installs no development package: it exports, under the
// library's own soname, the symbols the SDK uses and nothing else.
type stub struct {
	soname string
	// source is C that defines the symbols, and versions the linker's
	// version script for those the library versions.
	source, versions string
}

// stubName is the link name of a stub. It differs from the library's, so an
// application that links the library itself finds the whole one.
func stubName(library string) string { return "BitmeadowSystem-" + library }

// readStub describes the part of the library at path that needed names.
func readStub(path string, needed map[string]bool) (stub, error) {
	file, err := elf.Open(path)
	if err != nil {
		return stub{}, err
	}
	defer file.Close()
	sonames, err := file.DynString(elf.DT_SONAME)
	if err != nil || len(sonames) != 1 {
		return stub{}, fmt.Errorf("%s names no soname: %v", path, err)
	}
	symbols, err := file.DynamicSymbols()
	if err != nil {
		return stub{}, err
	}
	versions, err := file.DynamicVersions()
	if err != nil {
		return stub{}, err
	}
	slices.SortFunc(symbols, func(a, b elf.Symbol) int { return strings.Compare(a.Name, b.Name) })
	s := stub{soname: sonames[0]}
	var source strings.Builder
	versioned := map[string][]string{}
	for _, symbol := range symbols {
		if symbol.Section == elf.SHN_UNDEF || !needed[symbol.Name] || symbol.HasVersion && symbol.VersionIndex.IsHidden() {
			continue
		}
		if elf.ST_TYPE(symbol.Info) == elf.STT_OBJECT {
			// A program can copy the data, which takes its size.
			fmt.Fprintf(&source, "const char %s[%d] = {1};\n", symbol.Name, symbol.Size)
		} else {
			fmt.Fprintf(&source, "void %s(void) {}\n", symbol.Name)
		}
		if !symbol.HasVersion {
			continue
		}
		for _, version := range versions {
			if version.Index == symbol.VersionIndex.Index() && version.Flags&elf.VER_FLG_BASE == 0 {
				versioned[version.Name] = append(versioned[version.Name], symbol.Name)
			}
		}
	}
	if source.Len() == 0 {
		return stub{}, fmt.Errorf("the SDK uses nothing of %s", path)
	}
	s.source = source.String()
	var names []string
	for name := range versioned {
		names = append(names, name)
	}
	slices.Sort(names)
	for _, name := range names {
		s.versions += fmt.Sprintf("%s { global: %s; };\n", name, strings.Join(versioned[name], "; "))
	}
	return s, nil
}
