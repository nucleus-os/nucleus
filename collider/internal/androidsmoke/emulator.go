// Package androidsmoke drives the signed application on a disposable guest.
package androidsmoke

import (
	"context"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/android"
	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const imageDir = "system-images/android-37.2/google_apis"

var tools = []struct{ path, sum, dir string }{
	{"platform-tools_r37.0.0-linux.zip", "198ae156ab285fa555987219af237b31102fefe8b9d2bc274708a8d4f2865a07", ""},
	{"emulator-linux_x64-16970787.zip", "a4405349d8a9c52136ab7861e5331dc40e85574bd91cb8889a298a2ff4c52e26", ""},
	{"sys-img/google_apis/x86_64-37.2_r08.zip", "a32a005a723d11a22994b3593650eae23d3faaa6040a6ae57d037b523a2f725a", imageDir},
}

// Emulator uses Project's offline Gradle invocation. Debug signing is
// ephemeral, so only the test result becomes a reusable product.
func Emulator() task.Task {
	return lane("android-emulator", func(ctx context.Context, dir, apk string) error {
		return boot(ctx, dir, apk, smoke)
	})
}

// Device is a manually selected, confirmed run on a dedicated phone.
func Device() task.Task {
	return physicalLane("android-device", false)
}

func physicalLane(name string, validation bool) task.Task {
	t := lane(name, func(ctx context.Context, _, apk string) error {
		return device(ctx, apk, validation, app, exercise)
	})
	t.Holds = "android-device"
	t.Hardware = "an unlocked Android 17 arm64 test device with authorized adb"
	t.Interrupts = "the nominated Android test device's screen and input"
	return t
}

func device(ctx context.Context, apk string, validation bool, pkg string, verify func(context.Context, guest, string) error) error {
	serial := os.Getenv("NUCLEUS_TEST_ANDROID_SERIAL")
	if serial == "" || strings.HasPrefix(serial, "emulator-") {
		return fmt.Errorf("set NUCLEUS_TEST_ANDROID_SERIAL to a physical test device")
	}
	ctx, cancel := context.WithTimeout(ctx, 4*time.Minute)
	defer cancel()
	g := guest{adb: "adb", serial: serial, env: os.Environ(), validation: validation}
	for key, want := range map[string]string{"ro.kernel.qemu": "", "ro.product.cpu.abi": "arm64-v8a", "ro.build.version.sdk": "37"} {
		value, err := g.run(ctx, "shell", "getprop", key)
		if err != nil {
			return err
		}
		if value != want && !(key == "ro.kernel.qemu" && value == "0") {
			return fmt.Errorf("unsupported test device %s=%q", key, value)
		}
	}
	packages, err := g.run(ctx, "shell", "pm", "list", "packages", "-u", pkg)
	if err != nil {
		return err
	}
	if packages != "" {
		return fmt.Errorf("refusing to replace existing package: %s", packages)
	}
	return verify(ctx, g, apk)
}

func lane(name string, run func(context.Context, string, string) error) task.Task {
	t := android.Project("test."+name+".linux-x86_64", "android.host")
	t.Hardware = "KVM and an Android 17 x86_64 virtual device"
	t.Holds = name
	t.Recipe = identity.Module + "/internal/androidsmoke"
	t.Outputs = []string{"record"}
	build := t.Run
	t.Run = func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
		if _, err := build(ctx, env, dir); err != nil {
			return nil, err
		}
		apk := filepath.Join(dir, "gradle/projects/smoke-app/outputs/apk/debug/smoke-app-debug.apk")
		if err := run(ctx, dir, apk); err != nil {
			return nil, err
		}
		record := filepath.Join(dir, "passed")
		return map[string]string{"record": record}, os.WriteFile(record, []byte("passed\n"), 0644)
	}
	return t
}

type guest struct {
	adb, serial string
	env         []string
	validation  bool
}

func (g guest) run(ctx context.Context, args ...string) (string, error) {
	c := exec.CommandContext(ctx, g.adb, append([]string{"-s", g.serial}, args...)...)
	c.Env = g.env
	out, err := c.CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("adb %v: %w: %s", args, err, out)
	}
	return strings.TrimSpace(string(out)), nil
}

func boot(ctx context.Context, dir, apk string, verify func(context.Context, guest, string) error) error {
	if f, err := os.OpenFile("/dev/kvm", os.O_RDWR, 0); err != nil {
		return err
	} else {
		f.Close()
	}
	sdk := filepath.Join(dir, "sdk")
	if err := os.MkdirAll(filepath.Join(sdk, imageDir), 0755); err != nil {
		return err
	}
	for _, tool := range tools {
		store := cache.At(filepath.Join(filepath.Dir(filepath.Dir(dir)), "android-tools"))
		entry, err := store.Use(ctx, tool.sum, func(path string) bool { info, err := os.Stat(path); return err == nil && info.IsDir() }, func(staging string) error {
			lease, err := acquire.Fetch(ctx, "https://dl.google.com/android/repository/"+tool.path, tool.sum)
			if err != nil {
				return err
			}
			defer lease.Release()
			out, err := exec.CommandContext(ctx, "unzip", "-q", lease.Path, "-d", staging).CombinedOutput()
			if err != nil {
				return fmt.Errorf("extract %s: %w: %s", tool.path, err, out)
			}
			return nil
		})
		if err != nil {
			return err
		}
		defer entry.Release()
		entries, err := os.ReadDir(entry.Path)
		if err != nil {
			return err
		}
		for _, child := range entries {
			if err := os.Symlink(filepath.Join(entry.Path, child.Name()), filepath.Join(sdk, tool.dir, child.Name())); err != nil {
				return err
			}
		}
	}
	home, err := os.MkdirTemp(dir, "guest-")
	if err != nil {
		return err
	}
	avd := filepath.Join(home, "avd", "Nucleus.avd")
	if err := os.MkdirAll(avd, 0700); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(home, "avd", "Nucleus.ini"), []byte("path="+avd+"\ntarget=android-37.2\n"), 0600); err != nil {
		return err
	}
	config := "abi.type=x86_64\nhw.cpu.arch=x86_64\nhw.cpu.ncore=4\nhw.ramSize=4096\nhw.lcd.width=720\nhw.lcd.height=1280\nhw.lcd.density=320\nhw.gpu.enabled=yes\ndisk.dataPartition.size=4G\nimage.sysdir.1=" + imageDir + "/x86_64/\n"
	if err := os.WriteFile(filepath.Join(avd, "config.ini"), []byte(config), 0600); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, 4*time.Minute)
	defer cancel()
	g := guest{adb: filepath.Join(sdk, "platform-tools/adb"), serial: "emulator-5678", env: []string{"HOME=" + home, "PATH=/usr/bin:/bin", "ANDROID_HOME=" + sdk, "ANDROID_AVD_HOME=" + filepath.Dir(avd), "ANDROID_ADB_SERVER_PORT=15037", "ADB_SERVER_SOCKET=tcp:localhost:15037", "XDG_RUNTIME_DIR=" + home, "TMPDIR=" + home}}
	for _, port := range []string{"15037", "5678", "5679"} {
		probe, err := net.Listen("tcp4", "127.0.0.1:"+port)
		if err != nil {
			return fmt.Errorf("guest needs unused loopback port %s: %w", port, err)
		}
		probe.Close()
	}
	if _, err := g.run(ctx, "start-server"); err != nil {
		return err
	}
	defer func() {
		stop, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		g.run(stop, "kill-server")
	}()
	emu := exec.CommandContext(ctx, filepath.Join(sdk, "emulator/emulator"), "-avd", "Nucleus", "-port", "5678", "-no-window", "-no-audio", "-no-snapshot", "-no-boot-anim", "-no-metrics", "-accel", "on", "-gpu", "lavapipe", "-feature", "Vulkan")
	emu.Env = g.env
	log, err := os.Create(filepath.Join(dir, "guest.log"))
	if err != nil {
		return err
	}
	defer log.Close()
	emu.Stdout = log
	emu.Stderr = log
	if err := emu.Start(); err != nil {
		return err
	}
	done := make(chan error, 1)
	go func() { done <- emu.Wait(); close(done) }()
	defer func() {
		stop, finish := context.WithTimeout(context.Background(), 10*time.Second)
		defer finish()
		select {
		case <-done:
			return
		default:
		}
		g.run(stop, "emu", "kill")
		select {
		case <-done:
		case <-stop.Done():
			cancel()
			<-done
		}
	}()
	for {
		select {
		case <-ctx.Done():
			return fmt.Errorf("boot: %w: %s", ctx.Err(), tail(log.Name()))
		case err := <-done:
			return fmt.Errorf("emulator exited: %v: %s", err, tail(log.Name()))
		case <-time.After(time.Second):
			if v, _ := g.run(ctx, "shell", "getprop", "sys.boot_completed"); v == "1" {
				return verify(ctx, g, apk)
			}
		}
	}
}

func tail(path string) string {
	b, _ := os.ReadFile(path)
	return string(b[max(0, len(b)-4000):])
}

func smoke(ctx context.Context, g guest, apk string) error {
	for key, want := range map[string]string{"ro.kernel.qemu": "1", "ro.product.cpu.abilist": "arm64-v8a", "ro.build.version.sdk": "37"} {
		value, err := g.run(ctx, "shell", "getprop", key)
		if err != nil {
			return err
		}
		if !strings.Contains(value, want) {
			return fmt.Errorf("guest property %s=%q, require %s", key, value, want)
		}
	}
	features, err := g.run(ctx, "shell", "pm", "list", "features")
	if err != nil {
		return err
	}
	if !strings.Contains(features, "android.hardware.vulkan.version") {
		return fmt.Errorf("guest lacks Vulkan: %s", features)
	}
	vk, err := g.run(ctx, "shell", "cmd", "gpu", "vkjson")
	if err != nil {
		return err
	}
	if err := exercise(ctx, g, apk); err != nil {
		var caps []string
		for _, line := range strings.Split(vk, "\n") {
			if strings.Contains(line, "apiVersion") || strings.Contains(line, "deviceName") || strings.Contains(line, "maintenance1") {
				caps = append(caps, strings.TrimSpace(line))
			}
		}
		return fmt.Errorf("%w; guest Vulkan: %v", err, caps)
	}
	return nil
}
