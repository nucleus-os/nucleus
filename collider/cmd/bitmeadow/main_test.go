package main

import (
	"os"
	"os/exec"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androiddevice"
)

func TestSelection(t *testing.T) {
	if !compatible("x86_64,arm64-v8a", "37") || compatible("x86_64", "37") || compatible("arm64-v8a", "36") {
		t.Fatal("incorrect device eligibility")
	}
	phone := deviceInfo{Transport: androiddevice.Transport{Serial: "phone", State: "device"}, Eligible: true}
	locked := deviceInfo{Transport: androiddevice.Transport{Serial: "locked", State: "unauthorized"}}
	guest := deviceInfo{Transport: androiddevice.Transport{Serial: "guest", State: "device"}, Eligible: true}
	for _, tc := range []struct {
		list         []deviceInfo
		want, serial string
	}{
		{nil, "", ""},
		{[]deviceInfo{phone, locked}, "", "phone"},
		{[]deviceInfo{phone, locked}, "locked", ""},
		{[]deviceInfo{phone, guest}, "", ""},
		{[]deviceInfo{phone, guest}, "guest", "guest"},
		{[]deviceInfo{phone}, "absent", ""},
	} {
		got, err := selectDevice(tc.list, tc.want)
		if got != tc.serial || (err == nil) != (tc.serial != "") {
			t.Fatalf("selection %v: %s %v", tc, got, err)
		}
	}
}

// A configuration is SwiftPM's, and only a build on the platform's own
// host has one. Each refusal comes before the project is read.
func TestConfigurationRefusals(t *testing.T) {
	t.Chdir(t.TempDir())
	for _, tc := range []struct{ args, want string }{
		{"build -c fast", `--configuration is debug or release, not "fast"`},
		{"run --configuration fast", `--configuration is debug or release, not "fast"`},
		{"build --platform web -c release --output site", "--configuration selects a desktop build"},
		{"build --platform android -c release", "--configuration selects a desktop build"},
	} {
		err := execute(strings.Fields(tc.args))
		if err == nil || err.Error() != tc.want {
			t.Errorf("bitmeadow %s: %v, want %s", tc.args, err, tc.want)
		}
	}
}

func TestApplicationOnlyDependencies(t *testing.T) {
	const prefix = "github.com/bitmeadowhq/bitmeadow/collider/"
	for _, host := range []string{"linux/amd64", "darwin/arm64", "windows/amd64"} {
		t.Run(host, func(t *testing.T) {
			system, arch, _ := strings.Cut(host, "/")
			cmd := exec.CommandContext(t.Context(), "go", "list", "-mod=readonly", "-deps", ".")
			cmd.Env = append(os.Environ(), "GOOS="+system, "GOARCH="+arch, "CGO_ENABLED=0", "GOPROXY=off")
			out, err := cmd.CombinedOutput()
			if err != nil {
				t.Fatalf("resolve CLI packages: %v: %s", err, out)
			}
			for _, path := range strings.Fields(string(out)) {
				if relative, ok := strings.CutPrefix(path, prefix); ok {
					switch relative {
					case "internal/sdkformat", "internal/sdkrepo", "internal/sdkcandidate", "internal/product", "internal/admission", "internal/sdklayout":
					case "internal/winlayout", "internal/winproton", "internal/winprovision":
					case "internal/bitmeadowinstall", "internal/bitmeadowdoctor", "internal/toolarchive", "internal/acquire", "internal/maven", "internal/archive", "internal/androiddevice", "internal/cache", "internal/filelock", "internal/bitmeadowrun",
						"cmd/bitmeadow", "internal/bitmeadowbuild", "internal/androidapp", "internal/androidlink", "internal/swiftpmstage":
					default:
						t.Errorf("review new CLI dependency %s", relative)
					}
				}
			}
		})
	}
}
