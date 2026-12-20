package process

import (
	"runtime"
	"strings"
	"testing"
)

func TestAMacRootRefusesWhatOnlyAMountMakes(t *testing.T) {
	directory := t.TempDir()
	for name, root := range map[string]Root{
		"trees":             {Trees: []string{directory}},
		"the network":       {Network: true},
		"a remapped path":   {Binds: []Bind{{Source: directory, Target: "/elsewhere"}}},
		"a relative path":   {Binds: []Bind{{Source: "relative", Target: "relative"}}},
		"an unnamed reason": {Services: []Service{{Name: "com.apple.fonts"}}},
	} {
		if profile, err := root.Profile("report"); err == nil {
			t.Errorf("a root with %s made a profile:\n%s", name, profile)
		}
	}
}

func TestAProfileQuotesWhatAPathHolds(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("a profile names the paths of a Mac")
	}
	directory := t.TempDir()
	odd := directory + `/a "quoted\ name`
	profile, err := (&Root{}).Read(odd).Profile(`re"port`)
	if err != nil {
		t.Fatal(err)
	}
	for _, expected := range []string{`a \"quoted\\ name"`, `(with message "re\"port")`} {
		if !strings.Contains(profile, expected) {
			t.Errorf("the profile does not hold %s:\n%s", expected, profile)
		}
	}
}
