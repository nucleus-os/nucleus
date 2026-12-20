package linuxsdk

import (
	"bytes"
	"debug/elf"
	"errors"
	"fmt"

	"github.com/nucleus-os/nucleus/collider/internal/sdkarchive"
)

// readObject reads an ELF object's symbols.
func readObject(name string, data []byte) (sdkarchive.Object, error) {
	o := sdkarchive.Object{Name: name, Data: data, Defined: map[string]bool{}}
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
			o.Defined[symbol.Name] = binding == elf.STB_GLOBAL
		case binding == elf.STB_GLOBAL:
			o.Undefined = append(o.Undefined, symbol.Name)
		}
	}
	return o, nil
}
