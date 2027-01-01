// Package mobileprobe assembles unsigned UIKit fixtures. Signing and running
// a device build are deliberately separate from the reusable app tree.
package mobileprobe

import (
	"context"
	"debug/macho"
	"fmt"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const recipe = identity.Module + "/internal/mobileprobe"
const identifier = "cloud.bitmeadow.mobileprobe"
const executable = "MobileProbe"

// Manifest describes both the internal fixture and its public SDK control.
func Manifest(d macroot.Mobile) string {
	return fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>%[1]s</string>
<key>CFBundleName</key><string>%[1]s</string>
<key>CFBundleIdentifier</key><string>%[2]s</string>
<key>CFBundleSupportedPlatforms</key><array><string>%[3]s</string></array>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>MinimumOSVersion</key><string>%[4]s</string>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>UILaunchScreen</key><dict/>
<key>UIApplicationSupportsIndirectInputEvents</key><true/>
<key>CADisableMinimumFrameDurationOnPhone</key><true/>
<key>UISupportedInterfaceOrientations</key><array>
<string>UIInterfaceOrientationPortrait</string>
<string>UIInterfaceOrientationPortraitUpsideDown</string>
<string>UIInterfaceOrientationLandscapeLeft</string>
<string>UIInterfaceOrientationLandscapeRight</string>
</array>
<key>UIApplicationSceneManifest</key><dict>
<key>UIApplicationSupportsMultipleScenes</key><true/>
<key>UISceneConfigurations</key><dict/>
</dict>
</dict></plist>
`, executable, identifier, d.SDK, macroot.MobileMinimum)
}

// Both destinations are arm64. LC_BUILD_VERSION records their actual ABI.
func Verify(path string, d macroot.Mobile) error {
	f, err := macho.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	if f.Cpu != macho.CpuArm64 || f.Type != macho.TypeExec {
		return fmt.Errorf("expected arm64 executable for %s", d.Name)
	}
	for _, load := range f.Loads {
		raw := load.Raw()
		if len(raw) < 24 || f.ByteOrder.Uint32(raw) != 0x32 {
			continue
		}
		platform, minOS := f.ByteOrder.Uint32(raw[8:]), f.ByteOrder.Uint32(raw[12:])
		want := uint32(2) // PLATFORM_IOS
		if d == macroot.Simulator {
			want = 7 // PLATFORM_IOSSIMULATOR
		}
		if platform != want || fmt.Sprintf("%d.%d", minOS>>16, (minOS>>8)&255) != macroot.MobileMinimum || minOS&255 != 0 {
			return fmt.Errorf("%s has platform %d and minimum %#x", d.Name, platform, minOS)
		}
		return nil
	}
	return fmt.Errorf("%s lacks LC_BUILD_VERSION", d.Name)
}

func Bundle(d macroot.Mobile, program string) task.Task {
	return task.Task{Name: "app.MobileProbe." + d.Name, Role: role.MacOS, Target: d.Name, Recipe: recipe, Needs: []string{program}, Outputs: []string{"tree"},
		Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
			digest, err := env.Digest(program, "tree")
			return identity.Inputs{Arguments: []string{Manifest(d)}, Consumed: map[string]string{program + ".tree": digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			tree, err := env.Tree(ctx, program)
			if err != nil {
				return nil, err
			}
			binary := filepath.Join(tree, "bin", executable)
			if err := Verify(binary, d); err != nil {
				return nil, err
			}
			root := filepath.Join(dir, "app")
			bundle := filepath.Join(root, executable+".app")
			if err := os.MkdirAll(bundle, 0755); err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(bundle, "Info.plist"), []byte(Manifest(d)), 0644); err != nil {
				return nil, err
			}
			data, err := os.ReadFile(binary)
			if err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(bundle, executable), data, 0755); err != nil {
				return nil, err
			}
			fmt.Fprintf(env.Log, "%s %s minimum %s verified\n", executable, d.Name, macroot.MobileMinimum)
			output := filepath.Join(dir, "app.tar")
			return map[string]string{"tree": output}, archive.Write(root, output)
		}}
}
