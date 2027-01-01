package applesdk

import (
	"bytes"
	"debug/macho"
	"encoding/binary"
	"fmt"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkarchive"
)

// The bits of a Mach-O symbol's type and description that say what it is.
const (
	debugging = 0xe0
	external  = 0x01
	kind      = 0x0e
	weak      = 0x0080
	// entry is the size of a 64-bit symbol.
	entry = 16
)

// readObject reads a Mach-O object's symbols without the underscore that
// begins each C name.
func readObject(name string, data []byte) (sdkarchive.Object, error) {
	o := sdkarchive.Object{Name: name, Data: data, Defined: map[string]bool{}}
	file, err := macho.NewFile(bytes.NewReader(data))
	if err != nil {
		return o, fmt.Errorf("%s: %w", name, err)
	}
	if file.Type != macho.TypeObj || file.Cpu != macho.CpuArm64 || file.ByteOrder != binary.LittleEndian {
		return o, fmt.Errorf("%s is no arm64 object", name)
	}
	if file.Symtab == nil {
		return o, nil
	}
	for _, symbol := range file.Symtab.Syms {
		if symbol.Type&debugging != 0 || symbol.Type&external == 0 {
			continue
		}
		spelled := strings.TrimPrefix(symbol.Name, "_")
		// An undefined symbol with a value is a common one, which the object
		// defines.
		if symbol.Type&kind == 0 && symbol.Value == 0 {
			o.Undefined = append(o.Undefined, spelled)
		} else {
			o.Defined[spelled] = symbol.Desc&weak == 0
		}
	}
	return o, nil
}

// rename gives the C symbols an object defines or needs the names renamed
// maps them to. Nothing else in an object names a symbol by its text: a
// relocation holds the symbol's position. Xcode has no tool that does this.
func rename(data []byte, renamed map[string]string) ([]byte, error) {
	file, err := macho.NewFile(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	if file.Symtab == nil {
		return data, nil
	}
	result := bytes.Clone(data)
	// The load commands follow the 32-byte header. Each begins with its
	// kind and size.
	const header = 32
	command, word := header, func(at int) int { return int(binary.LittleEndian.Uint32(result[at:])) }
	for macho.LoadCmd(word(command)) != macho.LoadCmdSymtab {
		command += word(command + 4)
	}
	// The table's place and count, then the names' place and size.
	symbols, start, size := word(command+8), word(command+16), word(command+20)
	names := bytes.Clone(data[start : start+size])
	placed := map[string]uint32{}
	for i, symbol := range file.Symtab.Syms {
		to, ok := renamed[strings.TrimPrefix(symbol.Name, "_")]
		if !ok || symbol.Type&debugging != 0 || symbol.Type&external == 0 {
			continue
		}
		offset, ok := placed[to]
		if !ok {
			offset = uint32(len(names))
			placed[to] = offset
			names = append(append(append(names, '_'), to...), 0)
		}
		binary.LittleEndian.PutUint32(result[symbols+i*entry:], offset)
	}
	if len(placed) == 0 {
		return data, nil
	}
	for len(names)%8 != 0 {
		names = append(names, 0)
	}
	// The assembler writes the names last, where they can grow in place.
	if start+size == len(result) {
		result = result[:start]
	}
	for len(result)%8 != 0 {
		result = append(result, 0)
	}
	binary.LittleEndian.PutUint32(result[command+16:], uint32(len(result)))
	binary.LittleEndian.PutUint32(result[command+20:], uint32(len(names)))
	return append(result, names...), nil
}
