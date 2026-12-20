package linuxsdk

import (
	"strings"
	"testing"
)

// An application loads a system library only when it reaches it, so every
// stub is listed as needed only on use.
func TestScriptPutsTheArchiveBeforeItsSystemLibraries(t *testing.T) {
	text := script()
	if strings.Index(text, "-l"+code) > strings.Index(text, "AS_NEEDED") {
		t.Errorf("the script is %s", text)
	}
	for _, name := range systemLibraries {
		if !strings.Contains(text, " -l"+stubName(name)+" ") {
			t.Errorf("the script omits %s: %s", name, text)
		}
	}
}
