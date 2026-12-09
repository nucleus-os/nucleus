package skia

import (
	"slices"
	"strings"
	"testing"
)

// A key records placeholders for every host directory, so hosts that keep
// their checkout, build, or NDK elsewhere derive the same key.
func TestKeyArgumentsNameNoHostDirectory(t *testing.T) {
	for _, platform := range []Platform{Linux, MacOS, Android} {
		real := platform.Arguments(Directories{Source: "/real/source", Build: "/real/build", NDK: "/real/ndk"})
		if slices.ContainsFunc(platform.KeyArguments(), func(argument string) bool { return strings.Contains(argument, "/real/") }) {
			t.Errorf("%s: a key argument names a host directory", platform.Name)
		}
		for _, directory := range []string{"/real/source", "/real/build"} {
			if !slices.ContainsFunc(real, func(argument string) bool { return strings.Contains(argument, directory) }) {
				t.Errorf("%s: the build does not map %s out of its outputs", platform.Name, directory)
			}
		}
	}
	real := Android.Arguments(Directories{Source: "/s", Build: "/b", NDK: "/real/ndk"})
	if !slices.Contains(real, `ndk="/real/ndk"`) || !slices.ContainsFunc(real, func(argument string) bool { return strings.Contains(argument, "-ffile-prefix-map=/real/ndk=ndk") }) {
		t.Error("the Android build neither uses nor maps the host's NDK")
	}
}
