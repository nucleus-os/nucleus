package main

import (
	"encoding/xml"
	"slices"
	"strings"
	"testing"
)

func TestMobileLoginJob(t *testing.T) {
	dir := "/tmp/stage & <other> '$(example)'"
	args := []string{"-project", dir + "/Signing.xcodeproj", "PROBE_INPUT=" + dir}
	data := mobileJob(dir, "cloud.bitmeadow.mobile-123", args)
	var plist struct {
		Keys      []string `xml:"dict>key"`
		Arguments []string `xml:"dict>array>string"`
	}
	if err := xml.Unmarshal(data, &plist); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(plist.Keys, []string{"Label", "WorkingDirectory", "StandardOutPath", "StandardErrorPath", "RunAtLoad", "ProgramArguments"}) {
		t.Fatalf("unexpected launch settings: %v", plist.Keys)
	}
	got := plist.Arguments
	if len(got) != 4+len(args) || got[0] != "/bin/sh" || got[1] != "-c" ||
		!strings.HasPrefix(got[2], `/usr/bin/xcodebuild "$@"`) || strings.Contains(got[2], "example") ||
		!slices.Equal(got[4:], args) {
		t.Fatalf("expected literal Xcode arguments: %q", got)
	}
}

func TestMobileDestination(t *testing.T) {
	list := []byte(`{"result":{"devices":[
		{"hardwareProperties":{"reality":"physical","marketingName":"Phone","udid":"one"}},
		{"hardwareProperties":{"reality":"simulated","marketingName":"Phone","udid":"sim"}},
		{"hardwareProperties":{"reality":"physical","marketingName":"Tablet","udid":"two"}},
		{"hardwareProperties":{"reality":"physical","marketingName":"Tablet","udid":"three"}}
	]}}`)
	for _, name := range []string{"sim", "Tablet", "missing", ""} {
		if _, err := mobileDestination(list, name); err == nil {
			t.Errorf("unexpected selection for %q", name)
		}
	}
	for name, want := range map[string]string{"Phone": "one", "three": "three"} {
		if got, err := mobileDestination(list, name); err != nil || got != want {
			t.Errorf("selection for %q: %q, %v", name, got, err)
		}
	}
}
