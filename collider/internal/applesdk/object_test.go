package applesdk

import (
	"bytes"
	"debug/macho"
	"encoding/binary"
	"maps"
	"slices"
	"testing"
)

type symbol struct {
	name  string
	kind  byte
	desc  uint16
	value uint64
}

// mach is an arm64 object that holds only symbols.
func mach(t *testing.T, symbols []symbol) []byte {
	t.Helper()
	names := []byte{0}
	var entries bytes.Buffer
	for _, s := range symbols {
		n := macho.Nlist64{Name: uint32(len(names)), Type: s.kind, Desc: s.desc, Value: s.value}
		if err := binary.Write(&entries, binary.LittleEndian, n); err != nil {
			t.Fatal(err)
		}
		names = append(append(names, s.name...), 0)
	}
	const offset = 32 + 24
	var object bytes.Buffer
	for _, part := range []any{
		macho.FileHeader{Magic: macho.Magic64, Cpu: macho.CpuArm64, Type: macho.TypeObj, Ncmd: 1, Cmdsz: 24}, uint32(0),
		macho.SymtabCmd{Cmd: macho.LoadCmdSymtab, Len: 24, Symoff: offset, Nsyms: uint32(len(symbols)),
			Stroff: uint32(offset + entries.Len()), Strsize: uint32(len(names))},
		entries.Bytes(), names,
	} {
		if err := binary.Write(&object, binary.LittleEndian, part); err != nil {
			t.Fatal(err)
		}
	}
	return object.Bytes()
}

// Renaming reaches every external use and definition of a name, keeps each
// symbol's position, which relocations hold, and leaves local names.
func TestRenameKeepsEverySymbolInPlace(t *testing.T) {
	const section, undefined, private = 0x0f, 0x01, 0x1f
	data := mach(t, []symbol{
		{name: "_png_read", kind: 0x0e, value: 8},
		{name: "_png_read", kind: section, value: 16},
		{name: "_inflate", kind: undefined},
		{name: "__ZN4SkiaC1Ev", kind: private},
		{name: "_inline", kind: section, desc: weak},
		{name: "_common", kind: undefined, value: 4},
	})
	before, err := readObject("a.o", data)
	if err != nil {
		t.Fatal(err)
	}
	if want := map[string]bool{"png_read": true, "_ZN4SkiaC1Ev": true, "inline": false, "common": true}; !maps.Equal(before.Defined, want) {
		t.Errorf("defines %v, want %v", before.Defined, want)
	}
	if want := []string{"inflate"}; !slices.Equal(before.Undefined, want) {
		t.Errorf("needs %v, want %v", before.Undefined, want)
	}
	renamed, err := rename(data, map[string]string{"png_read": "bitmeadow_sdk_png_read", "inflate": "bitmeadow_sdk_inflate"})
	if err != nil {
		t.Fatal(err)
	}
	file, err := macho.NewFile(bytes.NewReader(renamed))
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, s := range file.Symtab.Syms {
		names = append(names, s.Name)
	}
	if want := []string{"_png_read", "_bitmeadow_sdk_png_read", "_bitmeadow_sdk_inflate", "__ZN4SkiaC1Ev", "_inline", "_common"}; !slices.Equal(names, want) {
		t.Errorf("the symbols are %v, want %v", names, want)
	}
}
