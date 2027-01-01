package release

import (
	"context"
	"encoding/json"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// platformPackage assembles one platform's package, as its task does, from
// a slice with these sources and downloads.
func platformPackage(t *testing.T, platform sdk.Platform, owner string, sources, downloads map[string]string) string {
	t.Helper()
	dir := t.TempDir()
	write := func(root string, files map[string]string) {
		t.Helper()
		for name, text := range files {
			path := filepath.Join(root, name)
			if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(path, []byte(text), 0644); err != nil {
				t.Fatal(err)
			}
		}
	}
	pkg, assets := filepath.Join(dir, "package"), filepath.Join(dir, "assets")
	write(pkg, sources)
	// The slice also holds its manifest and its binary in place.
	write(pkg, map[string]string{"Package.swift": "// the slice's own manifest\n", platform.Bundle + "/info.json": "{}\n"})
	write(assets, downloads)
	checksums := map[string]string{}
	for name := range downloads {
		checksum, err := sdkformat.SHA256File(filepath.Join(assets, name))
		if err != nil {
			t.Fatal(err)
		}
		checksums[name] = checksum
	}
	var binaries []string
	for _, name := range slices.Sorted(maps.Keys(downloads)) {
		target := platform
		if name == sdk.Slang.Asset() {
			target = sdk.Slang
		}
		binaries = append(binaries, target.RemoteBinary(checksums[name]))
	}
	section := "let sdkProducts: [Product] = []\nlet sdkDependencies: [Package.Dependency] = []\nlet sdkTargets: [Target] = [\n    " +
		strings.Join(binaries, ",\n    ") + "\n]\n"
	write(dir, map[string]string{"section": section})
	outputs := map[string]string{"section": filepath.Join(dir, "section")}
	symbols := filepath.Join(dir, "symbols")
	write(symbols, map[string]string{"modules.json": "{}\n"})
	for slot, root := range map[string]string{"package": pkg, "assets": assets, "symbols": symbols} {
		outputs[slot] = filepath.Join(dir, slot+".tar")
		if err := archive.Write(root, outputs[slot]); err != nil {
			t.Fatal(err)
		}
	}
	for _, mode := range contracts {
		outputs[mode] = filepath.Join(dir, mode+".json")
		write(dir, map[string]string{mode + ".json": owner + " " + mode})
	}
	env := &task.Env{Fetch: func(_ context.Context, producer, slot string) (string, error) { return outputs[slot], nil }}
	slice := Slice{Owner: owner, Task: "sdk.slice." + platform.Name, Platform: platform}
	produced, err := Package("sdk.package."+platform.Name, slice, "sdk.surface."+owner, "sdk.symbols."+owner).Run(t.Context(), env, filepath.Join(dir, "work"))
	if err != nil {
		t.Fatal(err)
	}
	return produced["release"]
}

// unify runs the unified assembly over package archives and returns the
// unpacked release, or the assembly's failure.
func unify(t *testing.T, packages map[string]string, order []string, site string, without ...sdkformat.Omission) (string, error) {
	t.Helper()
	dir := t.TempDir()
	env := &task.Env{Fetch: func(_ context.Context, producer, slot string) (string, error) {
		if producer == "sdk.docs" {
			if site == "" {
				return "", fmt.Errorf("sdk.docs has no product")
			}
			return site, nil
		}
		return packages[producer], nil
	}}
	produced, err := Unified("sdk.release", order, "sdk.docs", without).Run(t.Context(), env, filepath.Join(dir, "work"))
	if err != nil {
		return "", err
	}
	unpacked := filepath.Join(dir, "release")
	if err := archive.Extract(produced["release"], unpacked); err != nil {
		t.Fatal(err)
	}
	return unpacked, nil
}

// downloadPackage assembles, as its task does, the package of a platform
// whose SDK the Bitmeadow CLI installs.
func downloadPackage(t *testing.T, platform, asset, descriptor string) string {
	t.Helper()
	dir := t.TempDir()
	outputs := map[string]string{"zip": filepath.Join(dir, "zip"), "descriptor": filepath.Join(dir, "descriptor")}
	for slot, path := range outputs {
		if err := os.WriteFile(path, []byte(platform+" "+slot), 0644); err != nil {
			t.Fatal(err)
		}
	}
	env := &task.Env{Fetch: func(_ context.Context, producer, slot string) (string, error) { return outputs[slot], nil }}
	produced, err := Download{
		Platform: platform, Distribution: "distribution", Output: "zip", Asset: asset, Descriptor: descriptor,
		Verify: func(asset, descriptor string) (string, error) { return sdkformat.SHA256File(asset) },
	}.Package("sdk.package").Run(t.Context(), env, filepath.Join(dir, "work"))
	if err != nil {
		t.Fatal(err)
	}
	return produced["release"]
}

// altered repacks a package archive after change edits its unpacked tree.
func altered(t *testing.T, pkg string, change func(root string)) string {
	t.Helper()
	dir := t.TempDir()
	root := filepath.Join(dir, "package")
	if err := archive.Extract(pkg, root); err != nil {
		t.Fatal(err)
	}
	change(root)
	output := filepath.Join(dir, "package.tar")
	if err := archive.Write(root, output); err != nil {
		t.Fatal(err)
	}
	return output
}

func TestAVersionIsExactlyThePackagesEachPlatformAssembles(t *testing.T) {
	shared := map[string]string{"README.md": "Bitmeadow\n", "LICENSE": "Apache-2.0\n"}
	with := func(own map[string]string) map[string]string {
		files := map[string]string{}
		for _, group := range []map[string]string{shared, own} {
			for name, text := range group {
				files[name] = text
			}
		}
		return files
	}
	macOS := platformPackage(t, sdk.MacOS, role.MacOS, shared,
		map[string]string{sdk.MacOS.Asset(): "bitmeadow"})
	linux := platformPackage(t, sdk.Linux, role.Linux, with(map[string]string{"Sources/Wayland/Client.swift": "// client\n"}),
		map[string]string{sdk.Linux.Asset(): "skia", sdk.Slang.Asset(): "slang"})
	windows := platformPackage(t, sdk.Windows, role.Windows, shared,
		map[string]string{sdk.Windows.Asset(): "coff"})
	site := filepath.Join(t.TempDir(), "site.tar")
	if err := os.WriteFile(site, []byte("documentation"), 0644); err != nil {
		t.Fatal(err)
	}
	android := downloadPackage(t, "Android", "Android.zip", "BitmeadowAndroid.json")
	packages := map[string]string{
		"sdk.package.macos": macOS, "sdk.package.linux": linux, "sdk.package.windows": windows, "sdk.package.android": android,
	}
	order := []string{"sdk.package.macos", "sdk.package.linux", "sdk.package.windows", "sdk.package.android"}

	release, err := unify(t, packages, order, site)
	if err != nil {
		t.Fatal(err)
	}
	read := func(root, name string) string {
		t.Helper()
		data, err := os.ReadFile(filepath.Join(root, name))
		if err != nil {
			t.Fatal(err)
		}
		return string(data)
	}
	record := func(root string) (record sdkformat.Record) {
		t.Helper()
		if err := json.Unmarshal([]byte(read(root, sdkformat.RecordFile)), &record); err != nil {
			t.Fatal(err)
		}
		return record
	}
	unpack := func(pkg string) string {
		t.Helper()
		root := filepath.Join(t.TempDir(), "package")
		if err := archive.Extract(pkg, root); err != nil {
			t.Fatal(err)
		}
		return root
	}
	// Each platform evaluates the section its own package declares, and a
	// platform neither supports is told which ones are.
	manifest := read(release, "package/Package.swift")
	var sections []string
	for _, pkg := range []string{macOS, linux, windows} {
		part, err := section(read(unpack(pkg), "package/Package.swift"))
		if err != nil {
			t.Fatal(err)
		}
		sections = append(sections, part.Section)
	}
	wanted := "#if os(macOS)\n" + sections[0] + "#elseif os(Linux)\n" + sections[1] + "#elseif os(Windows)\n" + sections[2] + "#else\n#error(\"This Bitmeadow SDK supports macOS and Linux and Windows\")\n#endif\n"
	if !strings.Contains(manifest, wanted) {
		t.Errorf("the version's manifest does not give each platform its package's section:\n%s", manifest)
	}
	// The sources and descriptors are the union of the packages', and
	// nothing a slice held in place for a local consumer.
	for name, text := range map[string]string{
		"package/README.md": "Bitmeadow\n", "package/BitmeadowAndroid.json": "Android descriptor", "package/Sources/Wayland/Client.swift": "// client\n",
	} {
		if got := read(release, name); got != text {
			t.Errorf("%s holds %q", name, got)
		}
	}
	// It holds the interfaces measured of each platform's own build.
	for _, owner := range []string{role.MacOS, role.Linux, role.Windows} {
		for _, mode := range contracts {
			measured, err := readContract(filepath.Join(release, "package", "abi", ContractFile(owner, mode)))
			if err != nil || string(measured) != owner+" "+mode {
				t.Errorf("the version records the %s %s as %q: %v", owner, mode, measured, err)
			}
		}
	}
	for _, bundle := range []string{sdk.MacOS.Bundle, sdk.Linux.Bundle, sdk.Windows.Bundle} {
		if _, err := os.Stat(filepath.Join(release, "package", bundle)); err == nil {
			t.Errorf("the version carries the in-place binary %s", bundle)
		}
	}
	// Every download is the file its package holds, in the packages' order.
	joined := record(release)
	var held []sdkformat.Asset
	for _, pkg := range []string{macOS, linux, windows, android} {
		root := unpack(pkg)
		for _, asset := range record(root).Assets {
			held = append(held, asset)
			if read(release, asset.Name) != read(root, asset.Name) {
				t.Errorf("%s is not the download its package holds", asset.Name)
			}
		}
	}
	if !slices.Equal(joined.Assets, held) || len(held) != 5 {
		t.Errorf("the version records %v, and the packages hold %v", joined.Assets, held)
	}
	// Each says which platform it is for.
	var platforms []string
	for _, asset := range joined.Assets {
		platforms = append(platforms, asset.Platform)
	}
	if want := []string{"macOS", "Linux", "Linux", "Windows", "Android"}; !slices.Equal(platforms, want) {
		t.Errorf("the version's downloads are for %v, want %v", platforms, want)
	}
	// SwiftPM's come from the version's own release, whose number the
	// publisher fills in wherever the placeholder stands. A descriptor
	// names the one that is not SwiftPM's.
	if joined.VersionPlaceholder == "" || strings.Count(manifest, "/releases/download/"+joined.VersionPlaceholder+"/") != len(held)-1 {
		t.Errorf("the manifest does not download %d binaries from the version's release:\n%s", len(held)-1, manifest)
	}
	if read(release, DocsAsset) == "" {
		t.Error("the version carries no documentation")
	}
	if want := []string{"BitmeadowAndroid.json", "LICENSE", "Package.swift", "README.md", "Sources", "abi"}; !slices.Equal(joined.PackageEntries, want) {
		t.Errorf("the version records the entries %v, want %v", joined.PackageEntries, want)
	}

	refused := func(name string, packages map[string]string, order []string, site, reason string) {
		t.Helper()
		t.Run(name, func(t *testing.T) {
			if _, err := unify(t, packages, order, site); err == nil || !strings.Contains(err.Error(), reason) {
				t.Errorf("want a refusal naming %q, got %v", reason, err)
			}
		})
	}
	replacing := func(member, pkg string) map[string]string {
		changed := maps.Clone(packages)
		changed[member] = pkg
		return changed
	}
	write := func(path, text string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(text), 0644); err != nil {
			t.Fatal(err)
		}
	}
	refused("a shared path the packages disagree on", replacing("sdk.package.linux", altered(t, linux, func(root string) {
		write(filepath.Join(root, "package/README.md"), "Bitmeadow for Linux\n")
	})), order, site, "the packages disagree on README.md")
	refused("a platform two packages declare", replacing("sdk.package.linux", macOS), order, site,
		"another package already declares macOS")
	refused("a package that lost its manifest", replacing("sdk.package.linux", altered(t, linux, func(root string) {
		if err := os.Remove(filepath.Join(root, "package/Package.swift")); err != nil {
			t.Fatal(err)
		}
	})), order, site, "neither a manifest nor a descriptor declares "+sdk.Linux.Asset())
	refused("a package that lost its descriptor", replacing("sdk.package.android", altered(t, android, func(root string) {
		if err := os.Remove(filepath.Join(root, "package/BitmeadowAndroid.json")); err != nil {
			t.Fatal(err)
		}
	})), order, site, "it lost BitmeadowAndroid.json")
	refused("a download that is not the bytes its record names", replacing("sdk.package.macos", altered(t, macOS, func(root string) {
		write(filepath.Join(root, sdk.MacOS.Asset()), "another build")
	})), order, site, sdk.MacOS.Asset()+" is not the download its record names")
	refused("a download from another release", replacing("sdk.package.macos", altered(t, macOS, func(root string) {
		path := filepath.Join(root, "package/Package.swift")
		write(path, strings.Replace(read(root, "package/Package.swift"), sdkformat.DownloadURL(sdk.MacOS.Asset()),
			"https://github.com/"+sdkformat.Repository+"/releases/download/0.1.0/"+sdk.MacOS.Asset(), 1))
	})), order, site, "does not download "+sdk.MacOS.Asset()+" from the version's release")
	refused("an entry its record leaves out", replacing("sdk.package.linux", altered(t, linux, func(root string) {
		write(filepath.Join(root, "Extra.artifactbundle.zip"), "unrecorded")
	})), order, site, "it carries Extra.artifactbundle.zip, which its record does not name")
	refused("a manifest of several platforms", replacing("sdk.package.linux", altered(t, linux, func(root string) {
		write(filepath.Join(root, "package/Package.swift"), manifest)
	})), order, site, "its manifest is not one platform's section")
	refused("missing documentation", packages, order, "", "sdk.docs has no product")

	// A release that leaves a platform out says so and why, and carries
	// nothing of it.
	omission := sdkformat.Omission{Platform: "macOS", Reason: "no machine was available", Newest: "0.0.2"}
	fewer := slices.DeleteFunc(slices.Clone(order), func(name string) bool { return name == "sdk.package.macos" })
	without, err := unify(t, packages, fewer, site, omission)
	if err != nil {
		t.Fatal(err)
	}
	var partial sdkformat.Record
	if err := json.Unmarshal([]byte(read(without, sdkformat.RecordFile)), &partial); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(partial.Without, []sdkformat.Omission{omission}) || slices.ContainsFunc(partial.Assets, func(asset sdkformat.Asset) bool { return asset.Platform == "macOS" }) {
		t.Errorf("the release without macOS records %+v", partial)
	}
	partialManifest := read(without, "package/Package.swift")
	if strings.Contains(partialManifest, sdk.MacOS.Asset()) {
		t.Error("the release without macOS downloads its binary")
	}
	if want := "#elseif os(macOS)\n#error(\"This version of the Bitmeadow SDK does not include macOS. The newest version that does is 0.0.2.\")\n"; !strings.Contains(partialManifest, want) {
		t.Errorf("the manifest does not tell a Mac which version to use:\n%s", partialManifest)
	}
	if _, err := unify(t, packages, order, site, omission); err == nil || !strings.Contains(err.Error(), "the release leaves macOS out") {
		t.Errorf("a release carries the platform it leaves out: %v", err)
	}
}
