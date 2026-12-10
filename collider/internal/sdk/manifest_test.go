package sdk

import (
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
)

func TestEachPlatformRendersItsSection(t *testing.T) {
	graph, err := framework.Declared()
	if err != nil {
		t.Fatal(err)
	}
	for _, platform := range []Platform{MacOS, Linux} {
		section, err := Section(graph, platform.Platform, platform.localBinary())
		if err != nil {
			t.Fatalf("%s: %v", platform.Name, err)
		}
		for _, product := range Products {
			if !strings.Contains(section, `.target(name: "`+product+`"`) {
				t.Errorf("%s section declares no %s target", platform.Name, product)
			}
		}
		// Linux's host reaches swift-collections; macOS's reaches no
		// third-party package.
		depends := strings.Contains(section, `.package(url: "https://github.com/apple/swift-collections.git", revision:`)
		if depends != (platform == Linux) {
			t.Errorf("%s section's dependencies:\n%s", platform.Name, section)
		}
	}
}
