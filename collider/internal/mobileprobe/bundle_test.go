package mobileprobe

import (
	"debug/macho"
	"encoding/binary"
	"os"
	"path/filepath"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
)

func TestExecutableDestination(t *testing.T) {
	path := filepath.Join(t.TempDir(), executable)
	for _, tc := range []struct {
		platform, minimum uint32
		device, simulator bool
	}{
		{2, 27 << 16, true, false},
		{7, 27 << 16, false, true},
		{1, 27 << 16, false, false},
		{2, 26 << 16, false, false},
		{7, 27<<16 | 1, false, false},
	} {
		// A 64-bit Mach header followed by one build_version_command.
		var data []byte
		for _, word := range []uint32{macho.Magic64, uint32(macho.CpuArm64), 0, uint32(macho.TypeExec), 1, 24, 0, 0, 0x32, 24, tc.platform, tc.minimum, 0, 0} {
			data = binary.LittleEndian.AppendUint32(data, word)
		}
		if err := os.WriteFile(path, data, 0600); err != nil {
			t.Fatal(err)
		}
		for d, want := range map[macroot.Mobile]bool{macroot.Device: tc.device, macroot.Simulator: tc.simulator} {
			if err := Verify(path, d); (err == nil) != want {
				t.Errorf("%s platform %d minimum %#x: %v", d.Name, tc.platform, tc.minimum, err)
			}
		}
	}
}
