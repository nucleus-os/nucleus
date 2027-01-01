package androiddevice

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
)

// Run the test binary under the two SDK tool names to exercise real
// subprocess cancellation without reaching the developer's ADB server.
func TestMain(m *testing.M) {
	switch filepath.Base(os.Args[0]) {
	case "adb":
		if len(os.Args) < 4 || os.Args[1] != "-s" || os.Args[2] != "emulator-5608" || os.Getenv("ADB_SERVER_SOCKET") != "tcp:localhost:"+os.Getenv("ANDROID_ADB_SERVER_PORT") {
			os.Exit(2)
		}
		home := os.Getenv("HOME")
		marker := func(name string) {
			if err := os.WriteFile(filepath.Join(home, name), nil, 0600); err != nil {
				panic(err)
			}
		}
		switch strings.Join(os.Args[3:], " ") {
		case "start-server":
			marker("started")
		case "shell getprop sys.boot_completed":
			fmt.Println("1")
		case "emu kill":
			marker("stop")
		case "kill-server":
			marker("../stopped")
		default:
			os.Exit(3)
		}
		os.Exit(0)
	case "emulator":
		for {
			if _, err := os.Stat(filepath.Join(os.Getenv("HOME"), "stop")); err == nil {
				os.Exit(0)
			}
			time.Sleep(10 * time.Millisecond)
		}
	}
	os.Exit(m.Run())
}

func TestPrivateGuest(t *testing.T) {
	for _, mode := range []string{"cancel", "callback failure", "launch failure", "busy server"} {
		t.Run(mode, func(t *testing.T) {
			root := t.TempDir()
			exe, err := os.Executable()
			if err != nil {
				t.Fatal(err)
			}
			for _, tool := range []string{"platform-tools/adb", "emulator/emulator"} {
				if mode == "launch failure" && tool == "emulator/emulator" {
					continue
				}
				path := filepath.Join(root, tool)
				if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
					t.Fatal(err)
				}
				if err := os.Symlink(exe, path); err != nil {
					t.Fatal(err)
				}
			}
			port, err := net.Listen("tcp4", "127.0.0.1:0")
			if err != nil {
				t.Fatal(err)
			}
			defer port.Close()
			spec := Emulator{Directory: root, SDK: root, ServerPort: port.Addr().(*net.TCPAddr).Port, ConsolePort: 5608, Target: "android-37.2", ImageDir: "system-images/android-37.2/google_apis"}
			if mode != "busy server" {
				port.Close()
			}
			ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
			defer cancel()
			failed := errors.New("callback failed")
			called := false
			err = WithEmulator(ctx, spec, func(ctx context.Context, d Device) error {
				called = true
				var home string
				for _, v := range d.Env {
					if strings.HasPrefix(v, "HOME=") {
						home = strings.TrimPrefix(v, "HOME=")
					}
				}
				if filepath.Dir(home) != root {
					t.Fatalf("guest home %q", home)
				}
				if _, err := os.Stat(filepath.Join(home, "started")); err != nil {
					t.Fatal(err)
				}
				if mode == "cancel" {
					cancel()
					return ctx.Err()
				}
				return failed
			})
			if err == nil || called != (mode == "cancel" || mode == "callback failure") {
				t.Fatalf("called=%t err=%v", called, err)
			}
			if mode == "cancel" && !errors.Is(err, context.Canceled) || mode == "callback failure" && !errors.Is(err, failed) {
				t.Fatal(err)
			}
			if homes, _ := filepath.Glob(filepath.Join(root, "guest-*")); len(homes) > 0 {
				t.Fatalf("left homes %v", homes)
			}
			_, err = os.Stat(filepath.Join(root, "stopped"))
			if mode == "busy server" && !os.IsNotExist(err) || mode != "busy server" && err != nil {
				t.Fatalf("server cleanup: %v", err)
			}
		})
	}
}

func TestSDKLeaseCleanup(t *testing.T) {
	root := t.TempDir()
	store := cache.At(t.TempDir())
	key := strings.Repeat("a", 64)
	lease, err := store.Use(t.Context(), key, func(path string) bool {
		_, err := os.Stat(filepath.Join(path, "platform-tools"))
		return err == nil
	}, func(path string) error {
		return os.MkdirAll(filepath.Join(path, "platform-tools"), 0755)
	})
	if err != nil {
		t.Fatal(err)
	}
	lease.Release()
	var sdk string
	err = WithSDK(t.Context(), root, store, []Tool{{SHA256: key}}, func(context.Context, string, string) (cache.Lease, error) {
		t.Fatal("download on cache hit")
		return cache.Lease{}, nil
	}, func(path string) error {
		sdk = path
		if _, err := os.Stat(filepath.Join(path, "platform-tools")); err != nil {
			t.Fatal(err)
		}
		return context.Canceled
	})
	if !errors.Is(err, context.Canceled) || sdk == "" {
		t.Fatal(err)
	}
	if _, err := os.Stat(sdk); !os.IsNotExist(err) {
		t.Fatalf("SDK survived session: %v", err)
	}
	if discarded, err := store.Discard(key); err != nil || !discarded {
		t.Fatalf("lease survived session: %v", err)
	}
}
