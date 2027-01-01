package bitmeadowdoctor

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/toolarchive"
)

// Check identifies a resolved component or explains why it is unavailable.
type Check struct {
	Name    string `json:"name"`
	Path    string `json:"path,omitempty"`
	Problem string `json:"problem,omitempty"`
}

// Report describes one inspection. Environment belongs only to the CLI process.
type Report struct {
	Ready       bool              `json:"ready"`
	Checks      []Check           `json:"checks"`
	Environment map[string]string `json:"-"`
}

func (r *Report) add(name, path, problem string) {
	r.Checks = append(r.Checks, Check{name, path, problem})
	if problem != "" {
		r.Ready = false
	}
}

func file(parts ...string) bool {
	info, err := os.Stat(filepath.Join(parts...))
	return err == nil && info.Mode().IsRegular()
}

func home(tool string) string {
	path, err := exec.LookPath(tool)
	if err != nil {
		return ""
	}
	path, err = filepath.EvalSymlinks(path)
	if err != nil {
		return ""
	}
	return filepath.Dir(filepath.Dir(path))
}

// The JVM can resolve user.home through passwd even when HOME points
// elsewhere. Keep the debug key and Gradle state in the selected home.
func userDirectories(env map[string]string) error {
	for name, subdir := range map[string]string{"ANDROID_USER_HOME": ".android", "GRADLE_USER_HOME": ".gradle"} {
		dir := os.Getenv(name)
		if dir == "" {
			home, err := os.UserHomeDir()
			if err != nil {
				return err
			}
			dir = filepath.Join(home, subdir)
		}
		if !filepath.IsAbs(dir) {
			return fmt.Errorf("%s must be absolute", name)
		}
		env[name] = dir
	}
	return nil
}

// Root is independent of Collider's build cache.
func Root() (string, error) {
	cache, err := os.UserCacheDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(cache, "bitmeadow", "android"), nil
}

// Inspect checks the locked SDK and its toolchain without installing anything
// unless the user explicitly opted in.
func Inspect(ctx context.Context, project, root, store string, install bool) Report {
	report := Report{Ready: true, Environment: map[string]string{}}
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		report.add("host", "", "Android builds require Linux x86_64")
		return report
	}
	p := provisioner{ctx, root, install, &report}
	sdk, err := p.sdk(project, store)
	if err != nil {
		report.add("bitmeadow-sdk", "", err.Error())
		return report
	}
	report.add("bitmeadow-sdk", filepath.Dir(sdk.Native), "")
	r := sdk.Requirements
	var tools toolarchive.Android
	data, err := os.ReadFile(filepath.Join(sdk.Native, "tools.json"))
	if err == nil {
		err = json.Unmarshal(data, &tools)
	}
	if err != nil || tools.Swift.SHA256 != r.CompilerSHA256 || tools.SwiftSDK.SHA256 != r.AndroidSDKSHA256 {
		report.add("tools", "", "missing or mismatched toolchain pins")
		return report
	}
	for _, pin := range []toolarchive.Pin{tools.Swift, tools.SwiftSDK, tools.NDK, tools.Platform, tools.BuildTools, tools.PlatformTools, tools.Gradle} {
		if _, err := hex.DecodeString(pin.SHA256); err != nil || !strings.HasPrefix(pin.URL, "https://") || len(pin.SHA256) != 64 {
			report.add("tools", "", "invalid toolchain download pin")
			return report
		}
	}
	env := report.Environment
	if err := userDirectories(env); err != nil {
		report.add("home", "", err.Error())
		return report
	}
	var bin []string
	java := os.Getenv("JAVA_HOME")
	if java == "" {
		java = home("javac")
	}
	release, _ := os.ReadFile(filepath.Join(java, "release"))
	if !filepath.IsAbs(java) || !file(java, "bin/java") || !file(java, "bin/javac") || !strings.Contains(string(release), "JAVA_VERSION=\""+r.JDK+".") {
		report.add("jdk", "", "install JDK "+r.JDK+" and set JAVA_HOME")
	} else {
		report.add("jdk", java, "")
		env["JAVA_HOME"] = java
		bin = append(bin, filepath.Join(java, "bin"))
	}
	swift := home("swiftc")
	if output, err := exec.CommandContext(ctx, "swiftc", "--version").Output(); err != nil || !strings.Contains(string(output), "("+r.Swift+")") || home("swift") != swift {
		swift = ""
	}
	if swift == "" {
		swift = p.tool("swift", "", tools.Swift, func(dir string) bool { return file(dir, "usr/bin/swiftc") && file(dir, "usr/bin/swift") }, func(tmp, _ string) error { return p.place("swift", tools.Swift, tmp) })
		if swift != "" {
			bin = append(bin, filepath.Join(swift, "usr/bin"))
		}
	} else {
		report.add("swift", swift, "")
	}
	android := os.Getenv("ANDROID_HOME")
	if android == "" {
		android = os.Getenv("ANDROID_SDK_ROOT")
	}
	ndk := os.Getenv("ANDROID_NDK_ROOT")
	if ndk == "" && android != "" {
		ndk = filepath.Join(android, "ndk", r.NDK)
	}
	ndk = p.tool("ndk", ndk, tools.NDK, func(dir string) bool {
		return version(filepath.Join(dir, "source.properties"), r.NDK) && file(dir, "toolchains/llvm/prebuilt/linux-x86_64/bin/clang")
	}, func(tmp, _ string) error { return p.place("ndk", tools.NDK, tmp) })
	if ndk != "" {
		env["ANDROID_NDK_ROOT"] = ndk
		bundle := r.Swift + "_android.artifactbundle"
		sdks := p.tool("swift-android", os.Getenv("BITMEADOW_SWIFT_SDKS"), []any{tools.SwiftSDK, ndk}, func(dir string) bool {
			base := filepath.Join(dir, bundle, "swift-android")
			headers, err := os.Stat(filepath.Join(base, "ndk-sysroot/usr/include/android/api-level.h"))
			expected, other := os.Stat(filepath.Join(ndk, "toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/include/android/api-level.h"))
			return err == nil && other == nil && os.SameFile(headers, expected) && file(base, "swift-sdk.json")
		}, func(tmp, _ string) error { return p.swiftBundle(tools.SwiftSDK, ndk, bundle, tmp) })
		if sdks != "" {
			env["BITMEADOW_SWIFT_SDKS"] = sdks
		}
	} else {
		report.add("swift-android", "", "requires the selected NDK")
	}
	pins := []toolarchive.Pin{tools.Platform, tools.BuildTools, tools.PlatformTools}
	android = p.tool("android", android, pins, func(dir string) bool {
		return file(dir, tools.Platform.Path, "android.jar") && file(dir, "build-tools", r.BuildTools, "apksigner") && file(dir, "build-tools", r.BuildTools, "aapt2") && file(dir, "platform-tools/adb")
	}, func(tmp, _ string) error {
		for i, pin := range pins {
			if err := p.place(fmt.Sprintf("android-%d", i), pin, tmp); err != nil {
				return err
			}
		}
		return nil
	})
	if android != "" {
		env["ANDROID_HOME"] = android
		env["ANDROID_SDK_ROOT"] = android
		adb := filepath.Join(android, "platform-tools/adb")
		if err := exec.CommandContext(ctx, adb, "version").Run(); err != nil {
			report.add("adb", adb, err.Error())
		} else {
			report.add("adb", adb, "")
		}
	}
	gradle := p.tool("gradle", home("gradle"), tools.Gradle, func(dir string) bool {
		return file(dir, "bin/gradle") && file(dir, "lib/gradle-core-"+r.Gradle+".jar")
	}, func(tmp, _ string) error { return p.place("gradle", tools.Gradle, tmp) })
	if gradle != "" {
		bin = append(bin, filepath.Join(gradle, "bin"))
	}
	if len(bin) > 0 {
		env["PATH"] = strings.Join(append(bin, os.Getenv("PATH")), string(os.PathListSeparator))
	}
	if init := p.repository(filepath.Join(sdk.Native, "gradle/gradle/verification-metadata.xml")); init != "" {
		env["BITMEADOW_GRADLE_INIT"] = init
	}
	return report
}
