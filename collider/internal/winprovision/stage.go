// Package winprovision acquires the Windows cross compiler inputs on Linux.
package winprovision

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winlayout"
)

// SwiftVersion identifies the installer whose Burn members we extract.
const SwiftVersion = "6.4.4"
const windowsSwiftTag = "swift-" + SwiftVersion + "-RELEASE"

func consent() error {
	if os.Getenv("XWIN_ACCEPT_LICENSE") != "1" {
		return fmt.Errorf("set XWIN_ACCEPT_LICENSE=1 after accepting the Microsoft license")
	}
	return nil
}

// Stage assembles a relocatable SDK and runtime in a private scratch directory.
// The caller owns cleanup of the installers and extraction tools.
func Stage(ctx context.Context, dir string, downloads cache.Store) error {
	if err := consent(); err != nil {
		return err
	}
	output := func(tool string, args ...string) (string, error) {
		cmd := exec.CommandContext(ctx, tool, args...)
		cmd.Dir = dir
		cmd.Env = append(os.Environ(), "LD_LIBRARY_PATH="+dir+"/tools/usr/lib/x86_64-linux-gnu")
		out, err := cmd.CombinedOutput()
		if err != nil {
			return "", fmt.Errorf("%s: %w\n%s", tool, err, out)
		}
		return string(out), nil
	}
	run := func(tool string, args ...string) error {
		_, err := output(tool, args...)
		return err
	}
	fetch := func(url, sum, name string) error {
		return acquire.DownloadIn(ctx, downloads, url, strings.ToLower(sum), filepath.Join(dir, name))
	}
	link := func(from, to string) error {
		dest := filepath.Join(dir, to)
		target, err := filepath.Rel(filepath.Dir(dest), filepath.Join(dir, from))
		if err != nil {
			return err
		}
		return os.Symlink(target, dest)
	}
	for _, deb := range []struct{ path, sum string }{
		{"universe/m/msitools/msitools_0.106+repack-3_amd64.deb", "16ff797b80db7677c12379f865e74145537471f97d415195c0db942bdaf4c4b4"},
		{"universe/m/msitools/libmsi-1.0-0_0.106+repack-3_amd64.deb", "9fe0b1ea8c26cada3f4a45b34a2a96a62e54b09c7fc886d3c309e24be9401dbc"},
		{"main/libg/libgsf/libgsf-1-114_1.14.53-1.1_amd64.deb", "f89d967ec790cdb28f3f22159b58ff068a42ac172a8961d66e7f7717e031068e"},
		{"universe/g/gcab/libgcab-1.0-0_1.6-4_amd64.deb", "5370c27e464d1b2cc9002f81795c2294ca731ad488563a4507def8b211e2fdae"},
		{"universe/c/cabextract/cabextract_1.11-2build1_amd64.deb", "c951dc9f6bc0b207a6fdc0b4e3ca1841749b6502b5aeca4f4ce2700c6654e62a"},
		{"main/libm/libmspack/libmspack0t64_0.11-1.1ubuntu0.26.10.1_amd64.deb", "0d4537ca7e3e34f9b5c785ee82321deae518b8c73e1beec5df41c99d6e1022b2"},
	} {
		if err := fetch("https://archive.ubuntu.com/ubuntu/pool/"+deb.path, deb.sum, "tool.deb"); err != nil {
			return err
		}
		if err := run("dpkg-deb", "-x", "tool.deb", "tools"); err != nil {
			return err
		}
	}
	if err := fetch("https://github.com/Jake-Shadle/xwin/releases/download/0.10.0/xwin-0.10.0-x86_64-unknown-linux-musl.tar.gz", "d870eb4b2f390878af6da1ccd3cf321d22fcb72720984853b4be732ae597fc88", "xwin.tar.gz"); err != nil {
		return err
	}
	if err := run("tar", "xf", "xwin.tar.gz", "--strip-components=1", "xwin-0.10.0-x86_64-unknown-linux-musl/xwin"); err != nil {
		return err
	}
	const vs = "https://download.visualstudio.microsoft.com/download/pr/b56fea77-2133-4e37-9404-fb00a1e401b8/9dd1e539adfb60e19ec4c2f259efdd42ce0f3e6314a607d5d6fe9b1ca0f460d2/VisualStudio.vsman"
	const digest = "dc30f7245f09744e1feaa15f122a6971280e9b72dd1090ce829213510bea0372"
	if err := fetch(vs, digest, "VisualStudio.vsman"); err != nil {
		return err
	}
	// A minimal channel fixes the package manifest instead of following VS latest.
	channel := fmt.Sprintf(`{"manifestVersion":"1.1","channelItems":[{"id":"Microsoft.VisualStudio.Manifests.VisualStudio","version":"17.14.37930.15","type":"Manifest","payloads":[{"fileName":"VisualStudio.vsman","sha256":"%s","size":17957816,"url":"%s"}]}]}`, digest, vs)
	if err := os.WriteFile(dir+"/channel.json", []byte(channel), 0600); err != nil {
		return err
	}

	if err := run(dir+"/xwin", "--accept-license", "--manifest", "channel.json", "--sdk-version", "10.0.26100", "--crt-version", winlayout.Toolset, "splat", "--use-winsysroot-style", "--preserve-ms-arch-notation", "--output", "ms"); err != nil {
		return err
	}
	var manifest struct {
		Packages []struct {
			ID       string
			Payloads []struct{ FileName, URL, SHA256 string }
		}
	}
	data, err := os.ReadFile(dir + "/VisualStudio.vsman")
	if err != nil {
		return err
	}
	if err := json.Unmarshal(data, &manifest); err != nil {
		return err
	}
	sdkFile := func(name, local string) error {
		for _, pkg := range manifest.Packages {
			if pkg.ID == "Win11SDK_10.0.26100" {
				for _, p := range pkg.Payloads {
					if p.FileName == "Installers/"+name {
						return fetch(p.URL, p.SHA256, local)
					}
				}
			}
		}
		return fmt.Errorf("no SDK payload %s", name)
	}
	if err := sdkFile("Universal CRT Headers Libraries and Sources-x86_en-us.msi", "ucrt.msi"); err != nil {
		return err
	}
	media, err := output(dir+"/tools/usr/bin/msiinfo", "export", "ucrt.msi", "Media")
	if err != nil {
		return err
	}
	for _, field := range strings.Fields(media) {
		if strings.HasSuffix(field, ".cab") && filepath.Base(field) == field {
			if err := sdkFile(field, field); err != nil {
				return err
			}
		}
	}
	extract := func(msi, dest string) error { return run(dir+"/tools/usr/bin/msiextract", "-C", dest, msi) }
	if err := extract("ucrt.msi", "crt26100"); err != nil {
		return err
	}
	const crt = "crt26100/Program Files/Windows Kits/10"
	if err := link(crt, "crt"); err != nil {
		return err
	}
	if err := fetch("https://download.swift.org/"+strings.ToLower(windowsSwiftTag)+"/windows10/"+windowsSwiftTag+"/"+windowsSwiftTag+"-windows10.exe", "ead2fd8269437d2fbb993f076f05d04824a93b685f0d290d0cedf4c35a51a525", "swift.exe"); err != nil {
		return err
	}
	// Burn member IDs belong to this exact installer hash.
	for _, pattern := range []string{"a1[02]", "a2[39]", "a3[012]"} {
		if err := run(dir+"/tools/usr/bin/cabextract", "-q", "-F", pattern, "swift.exe"); err != nil {
			return err
		}
	}
	for id, name := range map[string]string{"a23": "rtl.amd64", "a29": "windows", "a30": "sdk.windows.arm64", "a31": "sdk.windows.x64", "a32": "sdk.windows.x86"} {
		if err := link(id, name+".cab"); err != nil {
			return err
		}
	}
	if err := extract("a10", "runtime"); err != nil {
		return err
	}
	if err := extract("a12", "platform"); err != nil {
		return err
	}
	const sdk = "platform/LocalApp/Programs/Swift/Platforms/" + SwiftVersion + "/Windows.platform/Developer/SDKs/Windows.sdk"
	if err := link(sdk, "sdk"); err != nil {
		return err
	}
	const vc = "ms/VC/Tools/MSVC/" + winlayout.Toolset + "/include"
	const kit = "ms/Windows Kits/10/"
	const inc = kit + "Include/10.0.26100/"
	for name, path := range map[string]string{"vcruntime": vc, "ucrt": crt + "/Include/10.0.26100.0/ucrt", "winsdk_shared": inc + "shared", "winsdk_um": inc + "um"} {
		if err := link(sdk+"/usr/share/"+name+".modulemap", path+"/module.modulemap"); err != nil {
			return err
		}
	}
	if err := link(sdk+"/usr/share/vcruntime.apinotes", vc+"/vcruntime.apinotes"); err != nil {
		return err
	}
	for _, alias := range []string{inc + "um/OCIdl.h", inc + "um/LZExpand.h", kit + "Lib/10.0.26100/um/x64/Imm32.lib"} {
		if err := link(filepath.Join(filepath.Dir(alias), strings.ToLower(filepath.Base(alias))), alias); err != nil {
			return err
		}
	}
	// The Windows SDK as its installer lays it out, holding the whole
	// Universal CRT, which xwin's lacks parts of. Collider's Windows tasks
	// read it beside the toolset.
	const layout = "kit/Include/10.0.26100.0/"
	if err := os.MkdirAll(dir+"/"+layout, 0755); err != nil {
		return err
	}
	if err := os.MkdirAll(dir+"/kit/Lib/10.0.26100.0", 0755); err != nil {
		return err
	}
	if err := link(crt+"/Include/10.0.26100.0/ucrt", layout+"ucrt"); err != nil {
		return err
	}
	for _, name := range []string{"shared", "um", "winrt", "cppwinrt"} {
		if err := link(inc+name, layout+name); err != nil {
			return err
		}
	}
	if err := link(crt+"/Lib/10.0.26100.0/ucrt", "kit/Lib/10.0.26100.0/ucrt"); err != nil {
		return err
	}
	if err := link(kit+"Lib/10.0.26100/um", "kit/Lib/10.0.26100.0/um"); err != nil {
		return err
	}
	return nil
}
