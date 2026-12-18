package linuxroot

import (
	"debug/elf"
	"encoding/binary"
	"fmt"
	"slices"
	"strings"
)

// Processor is the x86-64 level every Linux product is compiled for, and so
// the least processor that runs one. Each image and object a product is
// made of is marked as needing it, so the loader refuses a program by name
// on a lesser processor instead of starting code that processor cannot run.
// The environment's declaration takes the archive's packages built for the
// same level, its variant amd64v3.
const Processor = "x86-64-v3"

// ClangProcessor is what compiles C and C++ for Processor.
func ClangProcessor() []string { return []string{"-march=" + Processor} }

// SwiftProcessor is what compiles Swift for Processor, its imported C and
// C++ included. The Swift compiler generates code for the processor of the
// Clang it imports through. Its own -target-cpu only asks that Clang to
// tune for the name, and a level is no processor to tune for.
//
// With SSE3, libstdc++'s <random> includes an intrinsics header, so the
// importer's std module imports Clang's intrinsics module. That module's
// mm_malloc.h includes <stdlib.h>, which libstdc++ wraps inside std, and
// the importer refuses the cycle. Naming mm_malloc.h's guard leaves its
// two functions, _mm_malloc and _mm_free, out of what Swift imports, and
// the cycle with them.
func SwiftProcessor() []string {
	return []string{"-Xcc", "-march=" + Processor, "-Xcc", "-D__MM_MALLOC_H"}
}

// LinkProcessor is what a link through the Swift or Clang driver passes for
// the linker to mark the image as needing Processor. A program's start
// files may mark it too. A shared library has no start file that does, and
// a program linked on another system loads it.
func LinkProcessor() []string { return []string{"-Xlinker", "-z", "-Xlinker", Processor} }

// ProcessorMark is C source that marks the object it is compiled into as
// needing Processor, as GCC's -mneeded does and Clang has no flag for. A
// static library's objects carry it for the program another system links
// from them: the GNU linker gives the program the marks of the objects it
// takes in.
func ProcessorMark() string {
	bytes := make([]string, 0, len(processorNote()))
	for _, value := range processorNote() {
		bytes = append(bytes, fmt.Sprintf("%#02x", value))
	}
	return `__asm__(".pushsection .note.gnu.property,\"a\",@note\n"
        ".p2align 3\n"
        ".byte ` + strings.Join(bytes, ",") + `\n"
        ".popsection\n");
`
}

// RequireProcessor requires the Linux image or object at path to be marked
// as needing Processor and nothing above it. Less shows a link or a compile
// that left the mark out. More shows that the environment's packages need a
// processor above the one the products declare.
func RequireProcessor(path string) error {
	file, err := elf.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	marked := "no processor"
	if section := file.Section(".note.gnu.property"); section != nil {
		data, err := section.Data()
		if err != nil {
			return fmt.Errorf("read the properties of %s: %w", path, err)
		}
		if level := neededProcessor(data, file.ByteOrder, int(section.Addralign)); level != "" {
			marked = level
		}
	}
	if marked != Processor {
		return fmt.Errorf("%s is marked as needing %s, and a Linux product needs exactly %s", path, marked, Processor)
	}
	return nil
}

// processorLevels are the x86-64 levels, in the order of the bits that name
// them in a file's properties.
var processorLevels = []string{"x86-64-baseline", "x86-64-v2", "x86-64-v3", "x86-64-v4"}

const (
	// gnuProperties is the type of the note that holds a file's properties,
	// and x86NeededLevels the property whose bits name the x86-64 levels
	// the file needs.
	gnuProperties   = 5
	x86NeededLevels = 0xc0008002
)

// processorNote is the note that names Processor as needed, as a 64-bit
// little-endian file holds it.
func processorNote() []byte {
	order := binary.LittleEndian
	note := order.AppendUint32(nil, 4)
	note = order.AppendUint32(note, 16)
	note = order.AppendUint32(note, gnuProperties)
	note = append(note, 'G', 'N', 'U', 0)
	note = order.AppendUint32(note, x86NeededLevels)
	note = order.AppendUint32(note, 4)
	note = order.AppendUint32(note, 1<<slices.Index(processorLevels, Processor))
	return order.AppendUint32(note, 0)
}

// neededProcessor is the highest x86-64 level the notes in data, a
// .note.gnu.property section aligned to align, mark a file as needing. It
// is empty when they name none.
func neededProcessor(data []byte, order binary.ByteOrder, align int) string {
	if align < 4 {
		align = 4
	}
	pad := func(size int) int { return (size + align - 1) / align * align }
	level := ""
	for len(data) >= 12 {
		name, size, kind := int(order.Uint32(data)), int(order.Uint32(data[4:])), order.Uint32(data[8:])
		start := pad(12 + name)
		if start+size > len(data) {
			break
		}
		properties := data[start : start+size]
		data = data[min(pad(start+size), len(data)):]
		if kind != gnuProperties {
			continue
		}
		for len(properties) >= 8 {
			property, length := order.Uint32(properties), int(order.Uint32(properties[4:]))
			if 8+length > len(properties) {
				break
			}
			if property == x86NeededLevels && length >= 4 {
				bits := order.Uint32(properties[8:])
				for index, name := range processorLevels {
					if bits&(1<<index) != 0 {
						level = name
					}
				}
			}
			properties = properties[min(pad(8+length), len(properties)):]
		}
	}
	return level
}
