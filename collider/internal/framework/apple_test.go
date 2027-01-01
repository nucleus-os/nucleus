package framework

import (
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
)

func TestAppleCompileDestinations(t *testing.T) {
	for _, tc := range []struct {
		target, platform Platform
		triple, sdk      string
	}{
		{"", MacOS, "arm64-apple-macos27", "MacOSX"},
		{IOS, IOS, "arm64-apple-ios27.0", "iPhoneOS"},
		{IOSSimulator, IOSSimulator, "arm64-apple-ios27.0-simulator", "iPhoneSimulator"},
	} {
		chain := variant{Role: role.MacOS, Target: tc.target}.planned(role.Baseline{})
		if chain.platform != tc.platform {
			t.Errorf("target %q selected %q", tc.target, chain.platform)
		}
		for _, args := range [][]string{chain.swiftTarget, chain.clangTarget} {
			if !slices.Contains(args, tc.triple) || !strings.Contains(strings.Join(args, " "), "/"+tc.sdk+".platform/Developer/SDKs/"+tc.sdk) {
				t.Errorf("%s compile flags %v", tc.platform, args)
			}
		}
	}
}
