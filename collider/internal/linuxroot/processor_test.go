package linuxroot

import (
	"encoding/binary"
	"testing"
)

// properties is a .note.gnu.property section of a 64-bit file that holds
// the given properties, each a type and a 32-bit value.
func properties(values ...[2]uint32) []byte {
	order := binary.LittleEndian
	var body []byte
	for _, value := range values {
		body = order.AppendUint32(body, value[0])
		body = order.AppendUint32(body, 4)
		body = order.AppendUint32(body, value[1])
		body = order.AppendUint32(body, 0)
	}
	note := order.AppendUint32(nil, 4)
	note = order.AppendUint32(note, uint32(len(body)))
	note = order.AppendUint32(note, gnuProperties)
	note = append(note, 'G', 'N', 'U', 0)
	return append(note, body...)
}

// TestNeededProcessorIsTheHighestLevelAFileNames reads the properties a
// linker writes: a program's start files name every level up to theirs, a
// library the linker marked names its level alone, and a file that only
// declares other properties names none.
func TestNeededProcessorIsTheHighestLevelAFileNames(t *testing.T) {
	const controlFlow = 0xc0000002
	for name, test := range map[string]struct {
		section []byte
		want    string
	}{
		"a program of v3 start files":   {properties([2]uint32{x86NeededLevels, 0b0111}), "x86-64-v3"},
		"a library the linker marked":   {properties([2]uint32{x86NeededLevels, 0b0100}), "x86-64-v3"},
		"a program of baseline files":   {properties([2]uint32{x86NeededLevels, 0b0001}), "x86-64-baseline"},
		"a file above the level":        {properties([2]uint32{x86NeededLevels, 0b1111}), "x86-64-v4"},
		"after another property":        {properties([2]uint32{controlFlow, 3}, [2]uint32{x86NeededLevels, 0b0100}), "x86-64-v3"},
		"another property alone":        {properties([2]uint32{controlFlow, 3}), ""},
		"no note":                       {nil, ""},
		"a note cut short of its value": {properties([2]uint32{x86NeededLevels, 0b0100})[:20], ""},
	} {
		if got := neededProcessor(test.section, binary.LittleEndian, 8); got != test.want {
			t.Errorf("%s: read %q, want %q", name, got, test.want)
		}
	}
}

// TestTheMarkNamesTheProcessor reads the note an object carries the mark
// as: it names the processor the products are compiled for.
func TestTheMarkNamesTheProcessor(t *testing.T) {
	if got := neededProcessor(processorNote(), binary.LittleEndian, 8); got != Processor {
		t.Errorf("the mark names %q, and the products need %s", got, Processor)
	}
}
