package bitmeadowrun

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androiddevice"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
)

func TestSurfaceNames(t *testing.T) {
	const surface = "a12 SurfaceView[dev.test/cloud.bitmeadow.launcher.BitmeadowActivity]"
	list := "RequestedLayerState{Background for " + surface + "#1 parentId=2}\n" +
		"RequestedLayerState{" + surface + "#2 parentId=3}\n" +
		"RequestedLayerState{" + surface + "(BLAST)#4 parentId=2}\n" +
		"SurfaceView[dev.test.other/cloud.bitmeadow.launcher.BitmeadowActivity](BLAST)#5"
	if names := bufferIDs(list, "dev.test"); !slices.Equal(names, []string{"4"}) {
		t.Fatalf("unexpected layers %v", names)
	}
}

func TestPresented(t *testing.T) {
	const record = "Layer - app\n Is Buffer?: 1\n Owner Pid : 12\n Layer ID : 34\n Present State : Presented\n"
	if !presented(record, "12", "34") {
		t.Fatal("missed completed frame")
	}
	for _, dump := range []string{"", strings.Replace(record, "Presented", "Dropped", 1), strings.Replace(record, "?: 1", "?: 0", 1), strings.Replace(record, "12", "123", 1) + strings.Replace(record, "34", "345", 1)} {
		if presented(dump, "12", "34") {
			t.Fatalf("accepted wrong frame %q", dump)
		}
	}
}

// Model an existing installation and record the exact commands that could
// modify it. Never contact the host ADB server.
func TestMain(m *testing.M) {
	if filepath.Base(os.Args[0]) != "adb" {
		os.Exit(m.Run())
	}
	command := strings.Join(os.Args[3:], " ")
	f, err := os.OpenFile(os.Getenv("RECORD"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0600)
	if err != nil {
		panic(err)
	}
	fmt.Fprintln(f, command)
	f.Close()
	switch command {
	case "shell pm list packages -u dev.test":
		fmt.Println("package:dev.test")
	case "shell run-as dev.test test -f " + owner:
		if os.Getenv("FAIL") == "owner" {
			os.Exit(1)
		}
	case "install -r test.apk":
		if os.Getenv("FAIL") == "signature" {
			os.Exit(1)
		}
	case "shell pm path dev.test":
		fmt.Println("package:/data/app/~~test==/fixture/base.apk")
	case "shell sha256sum /data/app/~~test==/fixture/base.apk":
		fmt.Println("old  /data/app/~~test==/fixture/base.apk")
	case "shell dumpsys SurfaceFlinger --list":
		fmt.Println("RequestedLayerState{abc SurfaceView[dev.test/cloud.bitmeadow.launcher.BitmeadowActivity](BLAST)#128 parentId=125}")
	case "shell dumpsys window":
		fmt.Println("mCurrentFocus=Window{a u0 dev.test/cloud.bitmeadow.launcher.BitmeadowActivity}")
	case "shell pidof dev.test":
		fmt.Println("980")
	default:
		os.Exit(2)
	}
	os.Exit(0)
}

func TestSurfaceMustStillBelongToLaunch(t *testing.T) {
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	path := filepath.Join(dir, "adb")
	if err := os.Symlink(exe, path); err != nil {
		t.Fatal(err)
	}
	d := androiddevice.Device{ADB: path, Serial: "phone", Env: []string{"RECORD=" + filepath.Join(dir, "commands")}}
	for _, tc := range []struct {
		pid, id string
		live    bool
	}{
		{"980", "128", true},
		{"979", "128", false},
		{"980", "127", false},
	} {
		if currentSurface(t.Context(), d, "dev.test", tc.pid, tc.id) != tc.live {
			t.Errorf("wrong surface decision for %v", tc)
		}
	}
}

func TestFailedUpdateNeverLaunches(t *testing.T) {
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	for _, failure := range []string{"owner", "signature", "digest"} {
		t.Run(failure, func(t *testing.T) {
			root := t.TempDir()
			path := filepath.Join(root, "adb")
			if err := os.Symlink(exe, path); err != nil {
				t.Fatal(err)
			}
			record := filepath.Join(root, "commands")
			d := androiddevice.Device{ADB: path, Serial: "phone", Env: []string{"RECORD=" + record, "FAIL=" + failure}}
			_, err := Start(t.Context(), d, bitmeadowbuild.Result{ApplicationID: "dev.test", APK: "test.apk", SHA256: "new"}, "")
			data, readErr := os.ReadFile(record)
			commands := string(data)
			if readErr != nil || err == nil ||
				strings.Contains(commands, "am start") || strings.Contains(commands, "uninstall") ||
				strings.Contains(commands, "pm clear") || strings.Contains(commands, "install -r") != (failure != "owner") ||
				strings.Contains(commands, "sha256sum") != (failure == "digest") {
				t.Fatalf("failure %v: %s (%v)", err, commands, readErr)
			}
		})
	}
}
