// Package bitmeadowdoctor discovers and provisions the selected SDK's build tools.
package bitmeadowdoctor

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidapp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/maven"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/toolarchive"
)

type provisioner struct {
	ctx     context.Context
	root    string
	install bool
	report  *Report
}

func (p provisioner) downloads() cache.Store { return cache.At(filepath.Join(p.root, "downloads")) }

func (p provisioner) sdk(project, store string) (bitmeadowbuild.SDK, error) {
	if sdk, ok := bitmeadowbuild.CandidateSDK(p.ctx); ok {
		return sdk, nil
	}
	if !filepath.IsAbs(store) {
		return bitmeadowbuild.SDK{}, fmt.Errorf("BITMEADOW_ANDROID_SDKS must be absolute")
	}
	pin, err := bitmeadowbuild.Selection(project)
	if err != nil {
		return bitmeadowbuild.SDK{}, err
	}
	sdk, err := bitmeadowbuild.Resolve(project, store)
	if err == nil {
		return sdk, nil
	}
	if !p.install {
		return sdk, fmt.Errorf("%w; run bitmeadow doctor --platform android --yes to install a published SDK", err)
	}
	if _, stat := os.Lstat(filepath.Join(store, pin.Version)); !os.IsNotExist(stat) {
		return sdk, err
	}
	git := cache.At(filepath.Join(p.root, "git"))
	data, err := bitmeadowbuild.ReleaseDescriptor(p.ctx, project, pin, &git)
	if err != nil {
		return sdk, err
	}
	var desc androidapp.Descriptor
	if err := json.Unmarshal(data, &desc); err != nil {
		return sdk, err
	}
	if desc.Asset != androidapp.BundleName+".zip" {
		return sdk, fmt.Errorf("unexpected Android SDK asset %q", desc.Asset)
	}
	url := "https://github.com/bitmeadowhq/bitmeadow-sdk/releases/download/" + pin.Version + "/" + desc.Asset
	zip, err := acquire.FetchIn(p.ctx, p.downloads(), url, desc.SHA256)
	if err != nil {
		return sdk, err
	}
	defer zip.Release()
	return bitmeadowbuild.Install(store, pin, data, zip.Path)
}

func key(input any) string {
	data, err := json.Marshal(input)
	if err != nil {
		panic(err)
	}
	return fmt.Sprintf("%x", sha256.Sum256(data))
}

func (p provisioner) tool(name, local string, input any, valid func(string) bool, stage func(string, string) error) string {
	if filepath.IsAbs(local) && valid(local) {
		p.report.add(name, local, "")
		return local
	}
	base := filepath.Join(p.root, "tools", name)
	hash := key(input)
	dest := filepath.Join(base, hash)
	if !valid(dest) {
		if !p.install {
			p.report.add(name, "", "missing or incompatible, run bitmeadow doctor --platform android --yes")
			return ""
		}
		lease, err := cache.At(base).Use(p.ctx, hash, valid, func(tmp string) error {
			if err := stage(tmp, dest); err != nil {
				return err
			}
			if !valid(tmp) {
				return fmt.Errorf("installed %s failed validation", name)
			}
			return nil
		})
		if err != nil {
			p.report.add(name, "", err.Error())
			return ""
		}
		lease.Release()
	}
	p.report.add(name, dest, "")
	return dest
}

func (p provisioner) place(name string, pin toolarchive.Pin, root string) error {
	lease, err := acquire.FetchIn(p.ctx, p.downloads(), pin.URL, pin.SHA256)
	if err != nil {
		return err
	}
	defer lease.Release()
	return pin.Place(name, lease.Path, filepath.Join(filepath.Dir(root), name), root)
}

func (p provisioner) swiftBundle(pin toolarchive.Pin, ndk, bundle, root string) error {
	lease, err := acquire.FetchIn(p.ctx, p.downloads(), pin.URL, pin.SHA256)
	if err != nil {
		return err
	}
	defer lease.Release()
	if err := os.Mkdir(root, 0755); err != nil {
		return err
	}
	// The verified Swift release carries an external clang link. Its own
	// setup script replaces it with the selected local NDK's resources.
	unpack := exec.CommandContext(p.ctx, "tar", "-xzf", lease.Path, "-C", root)
	if out, err := unpack.CombinedOutput(); err != nil {
		return fmt.Errorf("unpack Swift SDK: %w: %s", err, out)
	}
	setup := exec.CommandContext(p.ctx, filepath.Join(root, bundle, "swift-android/scripts/setup-android-sdk.sh"))
	setup.Dir = root
	setup.Env = []string{"PATH=/usr/bin:/bin", "ANDROID_NDK_HOME=" + ndk}
	if out, err := setup.CombinedOutput(); err != nil {
		return fmt.Errorf("configure Swift SDK: %w: %s", err, out)
	}
	return nil
}

func (p provisioner) repository(metadata string) string {
	if init := os.Getenv("BITMEADOW_GRADLE_INIT"); init != "" && file(init) {
		p.report.add("maven", init, "")
		return init
	}
	pins, err := maven.ReadVerification(metadata)
	if err != nil {
		p.report.add("maven", "", err.Error())
		return ""
	}
	root := p.tool("maven", "", []any{pins, p.root}, func(path string) bool {
		if !file(path, "init.gradle") {
			return false
		}
		for _, pin := range pins {
			if !file(path, "repo", pin.Path) {
				return false
			}
		}
		return true
	}, func(tmp, dest string) error {
		err := maven.AcquireAll(p.ctx, pins, filepath.Join(tmp, "repo"), func(ctx context.Context, url, sum, path string) error {
			return acquire.DownloadIn(ctx, p.downloads(), url, sum, path)
		})
		if err != nil {
			return err
		}
		return os.WriteFile(filepath.Join(tmp, "init.gradle"), []byte(maven.Init(filepath.Join(dest, "repo"))), 0644)
	})
	if root == "" {
		return ""
	}
	return filepath.Join(root, "init.gradle")
}

func version(path, want string) bool {
	data, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	for line := range strings.SplitSeq(string(data), "\n") {
		k, v, _ := strings.Cut(line, "=")
		if strings.TrimSpace(k) == "Pkg.Revision" {
			return strings.TrimSpace(v) == want
		}
	}
	return false
}
