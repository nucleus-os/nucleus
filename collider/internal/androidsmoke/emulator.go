// Package androidsmoke drives the signed application on a disposable guest.
package androidsmoke

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/android"
	"github.com/nucleus-os/nucleus/collider/internal/androiddevice"
	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const imageDir = "system-images/android-37.2/google_apis"

// virtualDevice is what every emulator lane needs, so each runs only by name.
const virtualDevice = "KVM, a Vulkan GPU and an Android 17 x86_64 virtual device"

// limit bounds one lane, with every application on both renderers.
const limit = 8 * time.Minute

var tools = []androiddevice.Tool{
	androiddevice.PlatformTools(),
	{Path: "emulator-linux_x64-16970787.zip", SHA256: "a4405349d8a9c52136ab7861e5331dc40e85574bd91cb8889a298a2ff4c52e26", Dir: ""},
	{Path: "sys-img/google_apis/x86_64-37.2_r08.zip", SHA256: "a32a005a723d11a22994b3593650eae23d3faaa6040a6ae57d037b523a2f725a", Dir: imageDir},
}

// Emulator uses Project's offline Gradle invocation. Debug signing is
// ephemeral, so only the test result becomes a reusable product.
func Emulator() task.Task {
	return lane("android-emulator", func(ctx context.Context, dir, apk string) error {
		return boot(ctx, dir, apk, false, smoke)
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
	ctx, cancel := context.WithTimeout(ctx, limit)
	defer cancel()
	transport, err := androiddevice.Select(ctx, "adb", os.Environ(), serial)
	if err != nil {
		return err
	}
	g := guest{Device: transport, validation: validation}
	for key, want := range map[string]string{"ro.kernel.qemu": "", "ro.product.cpu.abi": "arm64-v8a", "ro.build.version.sdk": "37"} {
		value, err := g.Run(ctx, "shell", "getprop", key)
		if err != nil {
			return err
		}
		if value != want && !(key == "ro.kernel.qemu" && value == "0") {
			return fmt.Errorf("unsupported test device %s=%q", key, value)
		}
	}
	packages, err := g.Run(ctx, "shell", "pm", "list", "packages", "-u", pkg)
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
	t.Hardware = virtualDevice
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
	androiddevice.Device
	validation bool
}

func boot(ctx context.Context, dir, apk string, validation bool, verify func(context.Context, guest, string) error) error {
	if f, err := os.OpenFile("/dev/kvm", os.O_RDWR, 0); err != nil {
		return err
	} else {
		f.Close()
	}
	store, err := cache.Open("android-tools")
	if err != nil {
		return err
	}
	return androiddevice.WithSDK(ctx, dir, store, tools, acquire.Fetch, func(sdk string) error {
		ctx, cancel := context.WithTimeout(ctx, limit)
		defer cancel()
		return androiddevice.WithEmulator(ctx, androiddevice.Emulator{
			Directory: dir, SDK: sdk, Target: "android-37.2", ImageDir: imageDir, ServerPort: 15037, ConsolePort: 5678,
			Options: []string{"-no-window", "-no-audio", "-no-snapshot", "-no-boot-anim", "-no-metrics", "-accel", "on", "-gpu", "host",
				// The emulator allocates the memory it shares with the guest.
				// When the NVIDIA driver did, glyphs and pictures came out torn.
				"-feature", "Vulkan,VulkanAllocateHostMemory"},
			// The emulator otherwise opens an X display for OpenGL.
			Env: []string{"ANDROID_EGL_ON_EGL=1"},
		}, func(ctx context.Context, d androiddevice.Device) error { return verify(ctx, guest{d, validation}, apk) })
	})
}

var deviceName = regexp.MustCompile(`"deviceName" : "Goldfish GFXStream \((.+)\)"`)

// hostGPU names the device that the guest's Vulkan reaches through the
// emulator. It refuses one that draws on the CPU.
func hostGPU(vkjson string) (string, error) {
	match := deviceName.FindStringSubmatch(vkjson)
	if match == nil {
		return "", fmt.Errorf("guest names no host Vulkan device")
	}
	if strings.Contains(match[1], "llvmpipe") || strings.Contains(match[1], "SwiftShader") {
		return "", fmt.Errorf("guest draws on the CPU with %s", match[1])
	}
	return match[1], nil
}

func smoke(ctx context.Context, g guest, apk string) error {
	for key, want := range map[string]string{"ro.kernel.qemu": "1", "ro.product.cpu.abilist": "arm64-v8a", "ro.build.version.sdk": "37"} {
		value, err := g.Run(ctx, "shell", "getprop", key)
		if err != nil {
			return err
		}
		if !strings.Contains(value, want) {
			return fmt.Errorf("guest property %s=%q, require %s", key, value, want)
		}
	}
	features, err := g.Run(ctx, "shell", "pm", "list", "features")
	if err != nil {
		return err
	}
	if !strings.Contains(features, "android.hardware.vulkan.version") {
		return fmt.Errorf("guest lacks Vulkan: %s", features)
	}
	vk, err := g.Run(ctx, "shell", "cmd", "gpu", "vkjson")
	if err != nil {
		return err
	}
	gpu, err := hostGPU(vk)
	if err != nil {
		return err
	}
	fmt.Println("Android guest draws on", gpu)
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
