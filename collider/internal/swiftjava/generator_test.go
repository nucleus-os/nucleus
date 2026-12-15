package swiftjava

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestConfigSortsOnlySwiftIfConfigSets(t *testing.T) {
	input := `{"attributes":["z","a"],"features":["y","x"],"customConditions":[],"targetOSs":[],"targetArchitectures":[],"targetEnvironments":[],"targetRuntimes":["z","a"],"targetPointerAuthenticationSchemes":[],"targetObjectFileFormats":[],"targetAtomicBitWidths":[128,64,8],"compilerVersion":{"components":[6,4,3]},"other":["z","a"]}`
	path := filepath.Join(t.TempDir(), "config")
	if err := os.WriteFile(path, []byte(input), 0644); err != nil {
		t.Fatal(err)
	}
	if err := normalizeConfig(path); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{`"attributes":["a","z"]`, `"features":["x","y"]`, `"targetRuntimes":["a","z"]`, `"targetAtomicBitWidths":[128,64,8]`, `"components":[6,4,3]`, `"other":["z","a"]`} {
		if !strings.Contains(string(data), want) {
			t.Errorf("missing %s in %s", want, data)
		}
	}
}
