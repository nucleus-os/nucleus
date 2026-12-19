package linuxsdk

import (
	"bytes"
	"debug/elf"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

// An object is one relocatable file of the archive.
type object struct {
	name string
	data []byte
	// defined maps each symbol other objects can link to whether its
	// definition is strong, and undefined are the symbols it needs.
	defined   map[string]bool
	undefined []string
}

func readObject(name string, data []byte) (object, error) {
	o := object{name: name, data: data, defined: map[string]bool{}}
	file, err := elf.NewFile(bytes.NewReader(data))
	if err != nil {
		return o, fmt.Errorf("%s: %w", name, err)
	}
	symbols, err := file.Symbols()
	if err != nil && !errors.Is(err, elf.ErrNoSymbols) {
		return o, fmt.Errorf("%s: %w", name, err)
	}
	for _, symbol := range symbols {
		binding := elf.ST_BIND(symbol.Info)
		switch {
		case binding == elf.STB_LOCAL:
		case symbol.Section != elf.SHN_UNDEF:
			o.defined[symbol.Name] = binding == elf.STB_GLOBAL
		case binding == elf.STB_GLOBAL:
			o.undefined = append(o.undefined, symbol.Name)
		}
	}
	return o, nil
}

// readArchive reads the members of a static archive in the GNU format.
// Members can share a name, so each takes its position as well.
func readArchive(path string) ([]object, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	invalid := fmt.Errorf("%s is no regular static archive", path)
	rest, ok := bytes.CutPrefix(data, []byte("!<arch>\n"))
	if !ok {
		return nil, invalid
	}
	const header = 60
	library := strings.TrimSuffix(filepath.Base(path), ".a")
	var members []object
	for len(rest) > 0 {
		if len(rest) < header {
			return nil, invalid
		}
		name := strings.TrimSpace(string(rest[:16]))
		size, err := strconv.Atoi(strings.TrimSpace(string(rest[48:58])))
		if err != nil || size < 0 || size > len(rest)-header {
			return nil, invalid
		}
		body := rest[header : header+size]
		rest = rest[min(len(rest), header+size+size%2):]
		// The symbol index and the table of long names.
		if name == "/" || name == "//" || name == "/SYM64/" {
			continue
		}
		member, err := readObject(fmt.Sprintf("%s-%04d.o", library, len(members)), body)
		if err != nil {
			return nil, err
		}
		members = append(members, member)
	}
	return members, nil
}

// reachable selects the library objects a program that links any of roots
// can pull in, as a linker does: the first object that defines a symbol
// something selected needs. The rest could never reach an application.
func reachable(roots, library []object) []object {
	definer := map[string]int{}
	for i, o := range library {
		for name := range o.defined {
			if _, ok := definer[name]; !ok {
				definer[name] = i
			}
		}
	}
	held := map[string]bool{}
	var needed []string
	for _, o := range roots {
		for name := range o.defined {
			held[name] = true
		}
		needed = append(needed, o.undefined...)
	}
	selected := make([]bool, len(library))
	for len(needed) > 0 {
		name := needed[len(needed)-1]
		needed = needed[:len(needed)-1]
		if i, ok := definer[name]; ok && !held[name] && !selected[i] {
			selected[i] = true
			needed = append(needed, library[i].undefined...)
		}
	}
	var result []object
	for i, o := range library {
		if selected[i] {
			result = append(result, o)
		}
	}
	return result
}

// unresolved are the symbols objects need and none of them defines.
func unresolved(objects []object) map[string]bool {
	names := map[string]bool{}
	for _, o := range objects {
		for _, name := range o.undefined {
			names[name] = true
		}
	}
	for _, o := range objects {
		for name := range o.defined {
			delete(names, name)
		}
	}
	return names
}

// sharedNames are the C symbols the objects define under names that are not
// Nucleus's own. An application can bring its own copy of libpng, or its
// own code for a Wayland protocol, so the archive renames these. Weak
// definitions stay, since a linker folds them.
func sharedNames(objects []object) []string {
	var names []string
	for _, o := range objects {
		for name, strong := range o.defined {
			if strong && !strings.HasPrefix(name, "_Z") && !strings.HasPrefix(name, "$s") && !strings.HasPrefix(name, "nucleus_") {
				names = append(names, name)
			}
		}
	}
	slices.Sort(names)
	return slices.Compact(names)
}
