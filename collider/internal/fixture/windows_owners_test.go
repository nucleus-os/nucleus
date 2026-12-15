package fixture

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/modules"
)

// windowsOwners are the directories the declarations give the first-party
// modules, which the Windows experiment reads in place.
func windowsOwners(workspace string) map[string]string {
	paths := map[string]string{}
	for _, module := range modules.Nucleus {
		paths[module.Name] = filepath.Join(workspace, module.Path)
	}
	return paths
}

// The Windows experiment builds outside the catalog, so no task resolves its
// module map. Each header it names exists in the directory the declarations
// give that module, or beside the map for the fixture's own.
func TestWindowsModuleMapNamesDeclaredOwners(t *testing.T) {
	fixture, err := filepath.Abs("testdata/windows/graphics")
	if err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(fixture, "UI.modulemap"))
	if err != nil {
		t.Fatal(err)
	}
	owners := windowsOwners(filepath.Join(fixture, "../../../../../.."))
	entries := regexp.MustCompile(`(?s)module (\w+) \{.*?header "([^"]+)"`).FindAllStringSubmatch(string(data), -1)
	if len(entries) == 0 {
		t.Fatal("the module map names no header")
	}
	for _, entry := range entries {
		name, header := entry[1], filepath.Join(fixture, entry[2])
		owner, declared := owners[name]
		if !declared {
			owner = fixture
		}
		if _, err := os.Stat(header); err != nil {
			t.Errorf("%s: %v", name, err)
		} else if !strings.HasPrefix(header, owner+string(filepath.Separator)) {
			t.Errorf("%s reads %s outside its owner %s", name, header, owner)
		}
	}
}
