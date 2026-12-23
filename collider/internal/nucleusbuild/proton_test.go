package nucleusbuild

import (
	"slices"
	"strings"
	"testing"
)

func TestWindowsAsset(t *testing.T) {
	hash := strings.Repeat("b", 64)
	manifest := `#elseif os(Windows)
.binaryTarget(name: "NucleusWindows", url: "https://github.com/nucleus-os/nucleus-sdk/releases/download/0.0.4/NucleusWindows.xcframework.zip", checksum: "` + hash + `"),
.target(name: "NucleusLink", linkerSettings: [.linkedLibrary("vulkan"), .linkedLibrary("delayimp")])
#else
.linkedLibrary("other")`
	pin := Pin{Version: "0.0.4"}
	sum, flags, err := windowsAsset(manifest, pin)
	if err != nil || sum != hash || !slices.Equal(flags, []string{"-lvulkan", "-ldelayimp"}) {
		t.Fatalf("Windows asset: %s %v %v", sum, flags, err)
	}
	for _, bad := range []string{
		strings.Replace(manifest, "0.0.4", "0.0.3", 1),
		strings.Replace(manifest, "github.com", "example.org", 1),
		strings.Replace(manifest, hash, "bad", 1),
	} {
		if _, _, err := windowsAsset(bad, pin); err == nil {
			t.Fatalf("accepted %s", bad)
		}
	}
}

func TestWindowsSources(t *testing.T) {
	desc := `{"products":[{"name":"Viewer","targets":["App"]}],"targets":[{"name":"App","path":"Sources/App","sources":["A.swift","UI/B.swift"]}]}`
	target, sources, err := windowsSources([]byte(desc), "Viewer")
	if err != nil || target != "App" || len(sources) != 2 {
		t.Fatalf("target: %s %v %v", target, sources, err)
	}
	for _, bad := range []string{"../Outside.swift", "file.c", "/tmp/D.swift"} {
		if _, _, err := windowsSources([]byte(strings.Replace(desc, "A.swift", bad, 1)), "Viewer"); err == nil {
			t.Errorf("accepted %s", bad)
		}
	}
}
