package winprovision

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winlayout"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winproton"
)

const toolsKey = "swift-" + SwiftVersion + "-msvc-" + winlayout.Toolset + "-sdk-" + winlayout.Kit
const setup = "run bitmeadow doctor --platform windows --proton --yes"

// CacheRoot is the standalone application's Windows cache, independent of Collider.
func CacheRoot() (string, error) {
	root, err := os.UserCacheDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(root, "bitmeadow-windows"), nil
}

func location(env, section, key string) (string, error) {
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		return "", fmt.Errorf("Windows cross tools require Linux x86_64")
	}
	if root := os.Getenv(env); root != "" {
		if !filepath.IsAbs(root) {
			return "", fmt.Errorf("%s must be absolute", env)
		}
		return root, nil
	}
	root, err := CacheRoot()
	if err != nil {
		return "", err
	}
	return filepath.Join(root, section, key), nil
}

func validate(root string) error {
	layout := winlayout.Cross(root)
	for _, path := range append(append(layout.Headers(), layout.Libraries()...), layout.Resources) {
		if info, err := os.Stat(path); err != nil || !info.IsDir() {
			return fmt.Errorf("Windows cross toolchain missing %s", path)
		}
	}
	for _, path := range []string{
		layout.Resources + "/windows/x86_64/swiftrtT.obj",
		layout.Toolset + "/include/module.modulemap",
		layout.Kit + "/Include/" + winlayout.Kit + "/ucrt/corecrt_math.h",
		layout.Kit + "/Lib/" + winlayout.Kit + "/um/x64/kernel32.lib",
		root + "/runtime/swiftCore.dll",
	} {
		if info, err := os.Stat(path); err != nil || !info.Mode().IsRegular() || info.Size() == 0 {
			return fmt.Errorf("missing or empty Windows input %s", path)
		}
	}
	return nil
}

// Tools checks the selected cross tools. Only an explicit install may populate the managed cache.
func Tools(ctx context.Context, install bool) (string, error) {
	root, err := location("BITMEADOW_WINDOWS_ROOT", "toolchains", toolsKey)
	if err != nil {
		return "", err
	}
	err = validate(root)
	if err == nil || os.Getenv("BITMEADOW_WINDOWS_ROOT") != "" {
		return root, err
	}
	if !install {
		return "", fmt.Errorf("%w; %s", err, setup)
	}
	if err := consent(); err != nil {
		return "", err
	}
	base := filepath.Dir(root)
	downloads := cache.At(filepath.Join(filepath.Dir(base), acquire.Section))
	lease, err := cache.At(base).Use(ctx, toolsKey, func(path string) bool { return validate(path) == nil }, func(entry string) error {
		// Keep transient installers inside the store's disposable staging directory.
		scratch := filepath.Join(filepath.Dir(entry), "scratch")
		if err := os.Mkdir(scratch, 0700); err != nil {
			return err
		}
		if err := Stage(ctx, scratch, downloads); err != nil {
			return err
		}
		if err := os.Mkdir(entry, 0700); err != nil {
			return err
		}
		for _, name := range []string{"ms", "crt", "crt26100", "kit", "platform", "sdk", "runtime"} {
			if err := os.Rename(filepath.Join(scratch, name), filepath.Join(entry, name)); err != nil {
				return err
			}
		}
		return validate(entry)
	})
	if err != nil {
		return "", err
	}
	lease.Release()
	return root, nil
}

// Pin both the upstream release asset and the runnable files after extraction.
// Steam updates never change the CLI's managed runner.
const (
	runnerVersion = "GE-Proton11-19"
	runnerURL     = "https://github.com/GloriousEggroll/proton-ge-custom/releases/download/" + runnerVersion + "/" + runnerVersion + "-x86_64.tar.gz"
	runnerArchive = "84f8a906b3bf0597489050ddc709f205ba13668debeb412e26c921675b877f9f"
	runnerTree    = "02aefb518db9168438084fa1b4cc22c925909c0b5f8b5b56e00c34b74fe68f21"
)

func verifyRunner(root string, override bool) error {
	digest, err := winproton.TreeDigest(root)
	if os.IsNotExist(err) {
		return fmt.Errorf("%s missing at %s", runnerVersion, root)
	}
	if err != nil {
		return err
	}
	if digest == runnerTree || override && digest == winproton.Tree {
		return nil
	}
	return fmt.Errorf("unexpected Proton tree SHA-256 %s at %s", digest, root)
}

// Runner verifies the CLI runner or a supplied installation. Only an explicit
// install may download the pinned archive and replace a damaged managed tree.
func Runner(ctx context.Context, install bool) (string, error) {
	root, err := location("BITMEADOW_PROTON_ROOT", "proton", runnerVersion)
	if err != nil {
		return "", err
	}
	if os.Getenv("BITMEADOW_PROTON_ROOT") != "" {
		if err := verifyRunner(root, true); err != nil {
			return "", fmt.Errorf("%w; unset BITMEADOW_PROTON_ROOT or supply %s or normalized Proton Experimental 27263902", err, runnerVersion)
		}
		return root, nil
	}
	if !install {
		if err := verifyRunner(root, false); err != nil {
			return "", fmt.Errorf("%w; %s", err, setup)
		}
		return root, nil
	}
	base := filepath.Dir(root)
	store := cache.At(base)
	lease, err := store.Use(ctx, runnerVersion, func(path string) bool { return verifyRunner(path, false) == nil }, func(entry string) error {
		downloads := cache.At(filepath.Join(filepath.Dir(base), acquire.Section))
		archive, err := acquire.FetchIn(ctx, downloads, runnerURL, runnerArchive)
		if err != nil {
			return err
		}
		defer archive.Release()
		if err := os.Mkdir(entry, 0700); err != nil {
			return err
		}
		cmd := exec.CommandContext(ctx, "tar", "--no-same-owner", "--strip-components=1", "-xzf", archive.Path, "-C", entry)
		if out, err := cmd.CombinedOutput(); err != nil {
			return fmt.Errorf("extract: %w: %s", err, out)
		}
		return verifyRunner(entry, false)
	})
	if err != nil {
		return "", fmt.Errorf("install %s: %w", runnerVersion, err)
	}
	lease.Release()
	return root, nil
}
