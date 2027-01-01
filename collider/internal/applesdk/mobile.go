package applesdk

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/notices"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkarchive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// This local test package includes the non-rendering Simulator host. It
// must not enter the release assembly or advertise the desktop GPU API.
var MobileProducts = []string{"Bitmeadow", "BitmeadowFoundation"}

const mobileLibrary = "libBitmeadowMobile.a"
const mobilePrivacy = "sdk/ios/PrivacyInfo.xcprivacy"

var mobileResources = []string{"PrivacyInfo.xcprivacy", "LICENSE", "NOTICE", "THIRD-PARTY-NOTICES.txt"}

// Verify the app that Xcode produced. A valid package can still lose its
// resources if the client links only the static archive.
func VerifyMobileResources(root, app string) (string, error) {
	entries, err := os.ReadDir(app)
	if err != nil {
		return "", err
	}
	var bundles []string
	for _, entry := range entries {
		if entry.IsDir() && strings.HasSuffix(entry.Name(), "_"+linkTarget+".bundle") {
			bundles = append(bundles, entry.Name())
		}
	}
	if len(bundles) != 1 {
		return "", fmt.Errorf("expected one SDK resource bundle, found %v", bundles)
	}
	bundle := filepath.Join(app, bundles[0])
	for _, file := range mobileResources {
		source, err := os.ReadFile(filepath.Join(root, "Sources", linkTarget, file))
		if err != nil {
			return "", err
		}
		data, err := os.ReadFile(filepath.Join(bundle, file))
		if err != nil {
			return "", err
		}
		if len(data) == 0 || !bytes.Equal(data, source) {
			return "", fmt.Errorf("empty or altered SDK resource %s", file)
		}
	}
	return filepath.Join(bundle, filepath.Base(mobilePrivacy)), nil
}

func MobileArchive(build framework.Build, d macroot.Mobile) task.Task {
	name := "sdk.archive." + d.Name
	objects, interfaces := sdkarchive.Producers(build, MobileProducts)
	links, linkErr := systemLinks(build.Graph, MobileProducts, build.Platform())
	return task.Task{
		Name: name, Role: role.MacOS, Recipe: identity.Module + "/internal/applesdk", Tools: []string{"xcode"},
		Needs: sdkarchive.Union(objects, interfaces, []string{build.Skia}), Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			if linkErr != nil {
				return identity.Inputs{}, linkErr
			}
			if err := notices.CheckSDK(env.Workspace, build.Graph, build.Platform(), MobileProducts); err != nil {
				return identity.Inputs{}, err
			}
			consumed := map[string]string{}
			for slot, producers := range map[string][]string{"objects": objects, "interface": interfaces, "tree": {build.Skia}} {
				if err := framework.Consume(env, consumed, slot, producers...); err != nil {
					return identity.Inputs{}, err
				}
			}
			return identity.Inputs{Consumed: consumed, Arguments: append([]string{d.SDK, d.Triple}, links...)}, nil
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			root := filepath.Join(dir, "slice")
			if err := os.Mkdir(root, 0755); err != nil {
				return nil, err
			}
			if err := stage(ctx, env, name, dir, filepath.Join(root, mobileLibrary), build.Skia, objects, interfaces, links, &d); err != nil {
				return nil, err
			}
			path := root + ".tar"
			return map[string]string{"tree": path}, archive.Write(root, path)
		},
	}
}

func MobilePackage(graph framework.Graph) task.Task {
	platform := sdk.Platform{Target: "BitmeadowMobile", Bundle: "BitmeadowMobile.xcframework"}
	destinations := []struct {
		id     string
		target macroot.Mobile
	}{
		{"ios-arm64", macroot.Device},
		{"ios-arm64-simulator", macroot.Simulator},
	}
	var needs []string
	for _, destination := range destinations {
		needs = append(needs, "sdk.archive."+destination.target.Name)
	}
	manifest := func() (string, error) {
		var links []string
		for _, target := range []framework.Platform{framework.IOS, framework.IOSSimulator} {
			flags, err := systemLinks(graph, MobileProducts, target)
			if err != nil {
				return "", err
			}
			for _, flag := range flags {
				if !slices.Contains(links, flag) {
					links = append(links, flag)
				}
			}
		}
		return "// swift-tools-version: 6.4.4\nimport PackageDescription\n" +
			section(MobileProducts, links, platform.Target, platform.LocalBinary(), mobileResources...) +
			"let package = Package(name: \"BitmeadowSDK\", platforms: [.iOS(\"27\")], products: sdkProducts, targets: sdkTargets, swiftLanguageModes: [.v6], cxxLanguageStandard: .cxx20)\n", nil
	}
	return task.Task{
		Name: "sdk.test-package.ios", Role: role.MacOS, Recipe: identity.Module + "/internal/applesdk",
		Needs: needs, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			text, err := manifest()
			if err != nil {
				return identity.Inputs{}, err
			}
			files, err := identity.GitSources(ctx, env.Workspace, append(notices.Inputs(notices.SDK), "sdk/package/Sources/BitmeadowLink", mobilePrivacy))
			if err != nil {
				return identity.Inputs{}, err
			}
			used := map[string]string{}
			err = framework.Consume(env, used, "tree", needs...)
			return identity.Inputs{Arguments: []string{text}, Sources: files, Consumed: used}, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			root := filepath.Join(dir, "package")
			bundle := filepath.Join(root, platform.Bundle)
			text, err := manifest()
			if err != nil {
				return nil, err
			}
			if err := os.MkdirAll(filepath.Join(root, "Sources/BitmeadowLink"), 0755); err != nil {
				return nil, err
			}
			if err := sdk.CopyFile(filepath.Join(env.Workspace, "sdk/package/Sources/BitmeadowLink/Link.swift"), filepath.Join(root, "Sources/BitmeadowLink/Link.swift")); err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(root, "Package.swift"), []byte(text), 0644); err != nil {
				return nil, err
			}
			if err := notices.Install(env.Workspace, root, notices.SDK); err != nil {
				return nil, err
			}
			for _, file := range mobileResources {
				source := filepath.Join(root, file)
				if file == filepath.Base(mobilePrivacy) {
					source = filepath.Join(env.Workspace, mobilePrivacy)
				}
				if err := sdk.CopyFile(source, filepath.Join(root, "Sources", linkTarget, file)); err != nil {
					return nil, err
				}
			}
			if err := os.MkdirAll(bundle, 0755); err != nil {
				return nil, err
			}
			var entries []string
			for i, destination := range destinations {
				tree, err := env.Fetch(ctx, needs[i], "tree")
				if err != nil {
					return nil, err
				}
				if err := archive.Extract(tree, filepath.Join(bundle, destination.id)); err != nil {
					return nil, err
				}
				entries = append(entries, libraryEntry(destination.id, "ios", mobileLibrary, destination.target == macroot.Simulator))
			}
			if err := os.WriteFile(filepath.Join(bundle, "Info.plist"), []byte(metadata(entries...)), 0644); err != nil {
				return nil, err
			}
			path := root + ".tar"
			return map[string]string{"tree": path}, archive.Write(root, path)
		},
	}
}
