package process

import (
	"path/filepath"
	"slices"
	"testing"
)

func TestAContainedRunReadsBackWhatItsRootDeclares(t *testing.T) {
	read, write := t.TempDir(), t.TempDir()
	root := (&Root{}).Read(read).Write(write)
	arguments, err := root.containerArguments()
	if err != nil {
		t.Fatal(err)
	}
	// The command's own arguments may look like the container's.
	command := []string{"tool", containerRead, "--", "last"}
	binds, named, err := contained(append(append(arguments, "--"), command...))
	if err != nil || !slices.Equal(binds, root.Binds) || !slices.Equal(named, command) {
		t.Fatalf("binds %v, command %v, %v", binds, named, err)
	}
	for _, incomplete := range [][]string{nil, {"--"}, {containerRead, read}, {"--network", read, "--", "tool"}} {
		if _, _, err := contained(incomplete); err == nil {
			t.Errorf("%v was accepted", incomplete)
		}
	}
}

func TestAContainerRefusesWhatItCannotShow(t *testing.T) {
	here := t.TempDir()
	for name, root := range map[string]Root{
		"a tree":               {Trees: []string{here}},
		"the network":          {Network: true},
		"a path shown at":      {Binds: []Bind{{Source: here, Target: filepath.Join(here, "elsewhere")}}},
		"a relative path":      {Binds: []Bind{{Source: "here", Target: "here"}}},
		"another host's names": {Services: []Service{{Name: "service", Reason: "reason"}}},
	} {
		if _, err := root.containerArguments(); err == nil {
			t.Errorf("a container accepted %s", name)
		}
	}
}
