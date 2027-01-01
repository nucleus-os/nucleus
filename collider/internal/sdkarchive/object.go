// Package sdkarchive selects and reads the objects of a prebuilt SDK's
// archive. It holds what every platform's archive has in common.
package sdkarchive

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

// An Object is one relocatable file of the archive.
type Object struct {
	Name string
	Data []byte
	// Defined maps each symbol other objects can link to whether its
	// definition is strong, and Undefined are the symbols it needs. Both
	// are spelled as C spells them, without a platform's prefix.
	Defined   map[string]bool
	Undefined []string
}

// A Reader reads a platform's object format.
type Reader func(name string, data []byte) (Object, error)

// ReadArchive reads the members of a static archive in the GNU or the BSD
// format, which differ in how they hold a long name and the index. Members can share a name, so each takes its position as well.
func ReadArchive(path string, read Reader) ([]Object, error) {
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
	var members []Object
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
		if length, ok := strings.CutPrefix(name, "#1/"); ok {
			count, err := strconv.Atoi(length)
			if err != nil || count < 0 || count > len(body) {
				return nil, invalid
			}
			name, body = strings.TrimRight(string(body[:count]), "\x00"), body[count:]
		}
		// The symbol index and the table of long names.
		if name == "/" || name == "//" || name == "/SYM64/" || strings.HasPrefix(name, "__.SYMDEF") {
			continue
		}
		member, err := read(fmt.Sprintf("%s-%04d.o", library, len(members)), body)
		if err != nil {
			return nil, err
		}
		members = append(members, member)
	}
	return members, nil
}

// Reachable selects the library objects a program that links any of roots
// can pull in, as a linker does: the first object that defines a symbol
// something selected needs. The rest could never reach an application.
func Reachable(roots, library []Object) []Object {
	definer := map[string]int{}
	for i, o := range library {
		for name := range o.Defined {
			if _, ok := definer[name]; !ok {
				definer[name] = i
			}
		}
	}
	held := map[string]bool{}
	var needed []string
	for _, o := range roots {
		for name := range o.Defined {
			held[name] = true
		}
		needed = append(needed, o.Undefined...)
	}
	selected := make([]bool, len(library))
	for len(needed) > 0 {
		name := needed[len(needed)-1]
		needed = needed[:len(needed)-1]
		if i, ok := definer[name]; ok && !held[name] && !selected[i] {
			selected[i] = true
			needed = append(needed, library[i].Undefined...)
		}
	}
	var result []Object
	for i, o := range library {
		if selected[i] {
			result = append(result, o)
		}
	}
	return result
}

// Unresolved are the symbols objects need and none of them defines.
func Unresolved(objects []Object) map[string]bool {
	names := map[string]bool{}
	for _, o := range objects {
		for _, name := range o.Undefined {
			names[name] = true
		}
	}
	for _, o := range objects {
		for name := range o.Defined {
			delete(names, name)
		}
	}
	return names
}

// kept are the prefixes of the names SharedNames leaves.
var kept = []string{"_Z", "$s", "OBJC_", "bitmeadow_"}

// SharedNames are the C symbols the objects define under names that are not
// Bitmeadow's own. An application can bring its own copy of libpng, or its
// own code for a Wayland protocol, so the archive renames these. Weak
// definitions stay, since a linker folds them, and so do the mangled names
// of C++, Swift and Objective-C.
func SharedNames(objects []Object) []string {
	var names []string
	for _, o := range objects {
		for name, strong := range o.Defined {
			if strong && !slices.ContainsFunc(kept, func(prefix string) bool { return strings.HasPrefix(name, prefix) }) {
				names = append(names, name)
			}
		}
	}
	slices.Sort(names)
	return slices.Compact(names)
}
