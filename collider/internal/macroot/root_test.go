package macroot

import (
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

// install writes what Collider reads of an Xcode under applications: its
// version, its toolchain and its SDK by both names.
func install(t *testing.T, applications, name, short, build, sdk string) string {
	t.Helper()
	application := filepath.Join(applications, name)
	developer := filepath.Join(application, "Contents", "Developer")
	sdks := filepath.Join(developer, "Platforms", "MacOSX.platform", "Developer", "SDKs")
	for _, directory := range []string{
		filepath.Join(developer, "Toolchains", "XcodeDefault.xctoolchain", "usr"),
		filepath.Join(sdks, "MacOSX.sdk"),
	} {
		if err := os.MkdirAll(directory, 0755); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink("MacOSX.sdk", filepath.Join(sdks, "MacOSX"+sdk+".sdk")); err != nil {
		t.Fatal(err)
	}
	list := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
	<key>CFBundleShortVersionString</key><string>%s</string>
	<key>ProductBuildVersion</key><string>%s</string>
</dict></plist>
`, short, build)
	for path, text := range map[string]string{
		filepath.Join(application, "Contents", "version.plist"): list,
		filepath.Join(sdks, "MacOSX.sdk", "SDKSettings.json"):   fmt.Sprintf(`{"Version": %q}`, sdk),
	} {
		if err := os.WriteFile(path, []byte(text), 0644); err != nil {
			t.Fatal(err)
		}
	}
	return developer
}

func TestTheRolesXcodeIsFoundWhateverTheHostSelects(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("only a Mac has Xcode")
	}
	applications, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	older := install(t, applications, "Xcode_27.2.app", "27.2", "27B11", "27.2")
	role := install(t, applications, "Xcode_27.3.app", "27.3", "27C47", "27.3")
	const declared = "Xcode 27.3 (27C47)"

	for name, selection := range map[string]string{
		"the role's Xcode": role,
		"another Xcode":    older,
		"no Xcode":         filepath.Join(applications, "CommandLineTools"),
	} {
		xcode, err := Locate(declared, selection, applications)
		if err != nil {
			t.Fatalf("a host that selects %s: %v", name, err)
		}
		if xcode.Developer != role || xcode.Version != declared {
			t.Errorf("a host that selects %s builds with %s (%s), want %s", name, xcode.Developer, xcode.Version, role)
		}
		if want := filepath.Join(role, "Platforms", "MacOSX.platform", "Developer", "SDKs", "MacOSX27.3.sdk"); xcode.SDK != want {
			t.Errorf("the SDK is %s, want the name that carries its version, %s", xcode.SDK, want)
		}
	}
}

func TestAHostWithoutTheRolesXcodeBuildsWithTheOneItSelects(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("only a Mac has Xcode")
	}
	applications, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	newer := install(t, applications, "Xcode.app", "27.4", "27D5", "27.4")
	xcode, err := Locate("Xcode 27.3 (27C47)", newer, applications)
	if err != nil {
		t.Fatal(err)
	}
	if xcode.Developer != newer || xcode.Version != "Xcode 27.4 (27D5)" {
		t.Errorf("the host builds with %s (%s), want the Xcode it selects", xcode.Developer, xcode.Version)
	}

	_, err = Locate("Xcode 27.3 (27C47)", filepath.Join(applications, "CommandLineTools"), t.TempDir())
	if err == nil || !strings.Contains(err.Error(), "Xcode 27.3 (27C47)") {
		t.Errorf("a host with no Xcode reports %v, want an error that names the declared Xcode", err)
	}
}
