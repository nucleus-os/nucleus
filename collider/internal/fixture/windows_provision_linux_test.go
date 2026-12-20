package fixture

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/windispatch"
)

const (
	windowsSwiftTag    = "swift-" + windispatch.SwiftVersion + "-RELEASE"
	windowsSwiftSource = "swift-" + windowsSwiftTag
)

func windowsRoot(t *testing.T) string {
	t.Helper()
	path, err := filepath.Abs("../../../.nucleus/windows-cross")
	if err != nil {
		t.Fatal(err)
	}
	return path
}

// Include every relative name, entry kind, executable bit and file or
// symlink payload. Never follow the default prefix's drive mappings.
func windowsTreeDigest(root string) (string, error) {
	hash := sha256.New()
	err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || path == root {
			return err
		}
		name, err := filepath.Rel(root, path)
		if err != nil {
			return err
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		fmt.Fprintf(hash, "%q %o ", name, info.Mode()&(fs.ModeType|0100))
		switch {
		case entry.IsDir():
			fmt.Fprintln(hash)
		case entry.Type()&fs.ModeSymlink != 0:
			target, err := os.Readlink(path)
			if err != nil {
				return err
			}
			fmt.Fprintf(hash, "%q\n", target)
		case info.Mode().IsRegular():
			file, err := os.Open(path)
			if err != nil {
				return err
			}
			defer file.Close()
			content := sha256.New()
			if _, err := io.Copy(content, file); err != nil {
				return err
			}
			fmt.Fprintf(hash, "%x\n", content.Sum(nil))
		default:
			return fmt.Errorf("unexpected file %s", name)
		}
		return nil
	})
	return fmt.Sprintf("%x", hash.Sum(nil)), err
}

// Resolve through the same planner as collider build. Retain the extracted
// tree for the lifetime of its consumer, including the Swift CMake build.
func windowsDispatch(t *testing.T, name string) string {
	t.Helper()
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	repo, err := product.OpenRepository("ghcr.io/nucleus-os/products", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	verifier, err := product.NewVerifier("")
	if err != nil {
		t.Fatal(err)
	}
	session, err := plan.Run(t.Context(), plan.Options{
		Workspace: workspace, Log: os.Stderr, Repository: repo, Verifier: verifier,
	}, windispatch.Tasks(), []string{name})
	if session != nil {
		t.Cleanup(func() {
			if err := session.Close(); err != nil {
				t.Error(err)
			}
		})
	}
	if err != nil {
		t.Fatal(err)
	}
	tree, err := session.Env().Tree(t.Context(), name)
	if err != nil {
		t.Fatal(err)
	}
	return tree
}

// Provision only in this checkout. The SDK and runtime never enter a published product.
func TestWindowsProvision(t *testing.T) {
	if os.Getenv("NUCLEUS_WINDOWS_PROVISION") != "1" {
		t.Skip("local Windows SDK provisioning")
	}
	root := windowsRoot(t)
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	must(os.MkdirAll(filepath.Dir(root), 0700))
	if _, err := os.Stat(root); err == nil {
		for _, path := range []string{"sdk/usr/lib/swift/windows/x86_64/swiftrtT.obj", "crt/Include/10.0.26100.0/ucrt/corecrt_math.h", "ms/VC/Tools/MSVC/14.44.17.14/include/module.modulemap", "dxc-1.10.2611/bin/dxv", windowsSwiftSource + "/Runtimes/Resync.cmake"} {
			_, err := os.Stat(filepath.Join(root, path))
			must(err)
		}
		t.Log("using previously staged SDK and runtime sources", root)
		return
	} else if !os.IsNotExist(err) {
		t.Fatal(err)
	}
	dir, err := os.MkdirTemp(filepath.Dir(root), ".windows-stage-")
	must(err)
	defer os.RemoveAll(dir)
	run := func(tool string, args ...string) string {
		t.Helper()
		cmd := exec.CommandContext(t.Context(), tool, args...)
		cmd.Dir = dir
		cmd.Env = append(os.Environ(), "LD_LIBRARY_PATH="+dir+"/tools/usr/lib/x86_64-linux-gnu")
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("%s %v: %v\n%s", tool, args, err, out)
		}
		return string(out)
	}
	fetch := func(url, sum, name string) {
		t.Helper()
		t.Log("acquire", name)
		must(acquire.Download(t.Context(), url, strings.ToLower(sum), dir+"/"+name))
	}
	link := func(from, to string) {
		t.Helper()
		target, err := filepath.Rel(filepath.Dir(dir+"/"+to), dir+"/"+from)
		must(err)
		must(os.Symlink(target, dir+"/"+to))
	}
	for _, deb := range []struct{ path, sum string }{
		{"universe/m/msitools/msitools_0.106+repack-3_amd64.deb", "16ff797b80db7677c12379f865e74145537471f97d415195c0db942bdaf4c4b4"},
		{"universe/m/msitools/libmsi-1.0-0_0.106+repack-3_amd64.deb", "9fe0b1ea8c26cada3f4a45b34a2a96a62e54b09c7fc886d3c309e24be9401dbc"},
		{"main/libg/libgsf/libgsf-1-114_1.14.53-1.1_amd64.deb", "f89d967ec790cdb28f3f22159b58ff068a42ac172a8961d66e7f7717e031068e"},
		{"universe/g/gcab/libgcab-1.0-0_1.6-4_amd64.deb", "5370c27e464d1b2cc9002f81795c2294ca731ad488563a4507def8b211e2fdae"},
		{"universe/c/cabextract/cabextract_1.11-2build1_amd64.deb", "c951dc9f6bc0b207a6fdc0b4e3ca1841749b6502b5aeca4f4ce2700c6654e62a"},
		{"main/libm/libmspack/libmspack0t64_0.11-1.1ubuntu0.26.10.1_amd64.deb", "0d4537ca7e3e34f9b5c785ee82321deae518b8c73e1beec5df41c99d6e1022b2"},
	} {
		fetch("https://archive.ubuntu.com/ubuntu/pool/"+deb.path, deb.sum, "tool.deb")
		run("dpkg-deb", "-x", "tool.deb", "tools")
	}
	fetch("https://github.com/Jake-Shadle/xwin/releases/download/0.10.0/xwin-0.10.0-x86_64-unknown-linux-musl.tar.gz", "d870eb4b2f390878af6da1ccd3cf321d22fcb72720984853b4be732ae597fc88", "xwin.tar.gz")
	run("tar", "xf", "xwin.tar.gz", "--strip-components=1", "xwin-0.10.0-x86_64-unknown-linux-musl/xwin")
	const vs = "https://download.visualstudio.microsoft.com/download/pr/b56fea77-2133-4e37-9404-fb00a1e401b8/9dd1e539adfb60e19ec4c2f259efdd42ce0f3e6314a607d5d6fe9b1ca0f460d2/VisualStudio.vsman"
	const digest = "dc30f7245f09744e1feaa15f122a6971280e9b72dd1090ce829213510bea0372"
	fetch(vs, digest, "VisualStudio.vsman")
	// A minimal channel fixes the package manifest instead of following VS latest.
	channel := fmt.Sprintf(`{"manifestVersion":"1.1","channelItems":[{"id":"Microsoft.VisualStudio.Manifests.VisualStudio","version":"17.14.37930.15","type":"Manifest","payloads":[{"fileName":"VisualStudio.vsman","sha256":"%s","size":17957816,"url":"%s"}]}]}`, digest, vs)
	must(os.WriteFile(dir+"/channel.json", []byte(channel), 0600))
	if os.Getenv("XWIN_ACCEPT_LICENSE") != "1" {
		t.Fatal("set XWIN_ACCEPT_LICENSE=1 after accepting the Microsoft license")
	}
	run(dir+"/xwin", "--accept-license", "--manifest", "channel.json", "--sdk-version", "10.0.26100", "--crt-version", "14.44.17.14", "splat", "--use-winsysroot-style", "--preserve-ms-arch-notation", "--output", "ms")
	var manifest struct {
		Packages []struct {
			ID       string
			Payloads []struct{ FileName, URL, SHA256 string }
		}
	}
	data, err := os.ReadFile(dir + "/VisualStudio.vsman")
	must(err)
	must(json.Unmarshal(data, &manifest))
	sdkFile := func(name, local string) {
		for _, pkg := range manifest.Packages {
			if pkg.ID == "Win11SDK_10.0.26100" {
				for _, p := range pkg.Payloads {
					if p.FileName == "Installers/"+name {
						fetch(p.URL, p.SHA256, local)
						return
					}
				}
			}
		}
		t.Fatal("no SDK payload ", name)
	}
	sdkFile("Universal CRT Headers Libraries and Sources-x86_en-us.msi", "ucrt.msi")
	for _, field := range strings.Fields(run(dir+"/tools/usr/bin/msiinfo", "export", "ucrt.msi", "Media")) {
		if strings.HasSuffix(field, ".cab") && filepath.Base(field) == field {
			sdkFile(field, field)
		}
	}
	extract := func(msi, dest string) { run(dir+"/tools/usr/bin/msiextract", "-C", dest, msi) }
	extract("ucrt.msi", "crt26100")
	const crt = "crt26100/Program Files/Windows Kits/10"
	link(crt, "crt")
	fetch("https://download.swift.org/"+strings.ToLower(windowsSwiftTag)+"/windows10/"+windowsSwiftTag+"/"+windowsSwiftTag+"-windows10.exe", "ead2fd8269437d2fbb993f076f05d04824a93b685f0d290d0cedf4c35a51a525", "swift.exe")
	// Burn member IDs belong to this exact installer hash.
	for _, pattern := range []string{"a1[02]", "a2[39]", "a3[012]"} {
		run(dir+"/tools/usr/bin/cabextract", "-q", "-F", pattern, "swift.exe")
	}
	for id, name := range map[string]string{"a23": "rtl.amd64", "a29": "windows", "a30": "sdk.windows.arm64", "a31": "sdk.windows.x64", "a32": "sdk.windows.x86"} {
		link(id, name+".cab")
	}
	extract("a10", "runtime")
	extract("a12", "platform")
	const sdk = "platform/LocalApp/Programs/Swift/Platforms/" + windispatch.SwiftVersion + "/Windows.platform/Developer/SDKs/Windows.sdk"
	link(sdk, "sdk")
	const vc = "ms/VC/Tools/MSVC/14.44.17.14/include"
	const kit = "ms/Windows Kits/10/"
	const inc = kit + "Include/10.0.26100/"
	for name, path := range map[string]string{"vcruntime": vc, "ucrt": crt + "/Include/10.0.26100.0/ucrt", "winsdk_shared": inc + "shared", "winsdk_um": inc + "um"} {
		link(sdk+"/usr/share/"+name+".modulemap", path+"/module.modulemap")
	}
	link(sdk+"/usr/share/vcruntime.apinotes", vc+"/vcruntime.apinotes")
	for _, alias := range []string{inc + "um/OCIdl.h", inc + "um/LZExpand.h", kit + "Lib/10.0.26100/um/x64/Imm32.lib"} {
		link(filepath.Join(filepath.Dir(alias), strings.ToLower(filepath.Base(alias))), alias)
	}
	// The toolset and the Windows SDK as their installers lay them out, the
	// SDK holding the whole Universal CRT, which xwin's lacks parts of.
	// Collider's Windows tasks read these two.
	link("ms/VC/Tools/MSVC/14.44.17.14", "toolset")
	const layout = "kit/Include/10.0.26100.0/"
	must(os.MkdirAll(dir+"/"+layout, 0755))
	must(os.MkdirAll(dir+"/kit/Lib/10.0.26100.0", 0755))
	link(crt+"/Include/10.0.26100.0/ucrt", layout+"ucrt")
	for _, name := range []string{"shared", "um", "winrt", "cppwinrt"} {
		link(inc+name, layout+name)
	}
	link(crt+"/Lib/10.0.26100.0/ucrt", "kit/Lib/10.0.26100.0/ucrt")
	link(kit+"Lib/10.0.26100/um", "kit/Lib/10.0.26100.0/um")
	fetch("https://codeload.github.com/swiftlang/swift/tar.gz/refs/tags/"+windowsSwiftTag, "610eac504e85cb2d4c1137ba27354f17c61178d8769d2aa37d7e6ef2f3d8a788", "swift.tar.gz")
	run("tar", "xf", "swift.tar.gz")
	patch, err := filepath.Abs("testdata/windows/games-runtime.patch")
	must(err)
	run("patch", "-d", windowsSwiftSource, "-p1", "--batch", "-i", patch)
	fetch("https://github.com/microsoft/DirectXShaderCompiler/releases/download/v1.10.2611/linux_dxc_2026_11_25.x86_x64.tar.gz", "71ee050836a94a9086dd8dfae37c7aa82e7bec55743f4601c3c38d6fb648f005", "dxc.tar.gz")
	must(os.Mkdir(dir+"/dxc-1.10.2611", 0700))
	run("tar", "xf", "dxc.tar.gz", "-C", "dxc-1.10.2611")
	must(os.Rename(dir, root))
}
