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

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/task"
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
		checksum, err := sdk.SHA256File(filepath.Join(assets, name))
		if err != nil {
			t.Fatal(err)
		}
		checksums[name] = checksum
	}
	var binaries []string
	for _, name := range slices.Sorted(maps.Keys(downloads)) {
		target := platform
		switch {
		case platform == sdk.MacOS:
			target.Bundle = strings.TrimSuffix(name, ".zip")
			target.Target = strings.TrimSuffix(target.Bundle, ".xcframework")
		case name == sdk.Slang.Asset():
			target = sdk.Slang
		}
		binaries = append(binaries, target.RemoteBinary(platform.AssetTag(checksums), checksums[name]))
	}
	section := "let sdkProducts: [Product] = []\nlet sdkDependencies: [Package.Dependency] = []\nlet sdkTargets: [Target] = [\n    " +
		strings.Join(binaries, ",\n    ") + "\n]\n"
	write(dir, map[string]string{"section": section})
	outputs := map[string]string{"section": filepath.Join(dir, "section")}
	for slot, root := range map[string]string{"package": pkg, "assets": assets} {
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
	produced, err := Package("sdk.package."+platform.Name, slice, "sdk.surface."+owner).Run(t.Context(), env, filepath.Join(dir, "work"))
	if err != nil {
		t.Fatal(err)
	}
	return produced["release"]
}

// unify runs the unified assembly over package archives and returns the
// unpacked release, or the assembly's failure.
func unify(t *testing.T, packages map[string]string, order []string, site string) (string, error) {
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
	produced, err := Unified("sdk.release", order, "sdk.docs").Run(t.Context(), env, filepath.Join(dir, "work"))
	if err != nil {
		return "", err
	}
	unpacked := filepath.Join(dir, "release")
	if err := archive.Extract(produced["release"], unpacked); err != nil {
		t.Fatal(err)
	}
	return unpacked, nil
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

func TestAVersionIsExactlyThePackagesEachPlatformPublishes(t *testing.T) {
	shared := map[string]string{"README.md": "Nucleus\n", "LICENSE": "Apache-2.0\n"}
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
		map[string]string{"Nucleus.xcframework.zip": "nucleus", "NucleusSkia.xcframework.zip": "skia"})
	linux := platformPackage(t, sdk.Linux, role.Linux, with(map[string]string{"Sources/Wayland/Client.swift": "// client\n"}),
		map[string]string{sdk.Linux.Asset(): "skia", sdk.Slang.Asset(): "slang"})
	site := filepath.Join(t.TempDir(), "site.tar")
	if err := os.WriteFile(site, []byte("documentation"), 0644); err != nil {
		t.Fatal(err)
	}
	packages := map[string]string{"sdk.package.macos": macOS, "sdk.package.linux": linux}
	order := []string{"sdk.package.macos", "sdk.package.linux"}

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
	record := func(root string) (record Record) {
		t.Helper()
		if err := json.Unmarshal([]byte(read(root, RecordFile)), &record); err != nil {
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
	for _, pkg := range []string{macOS, linux} {
		part, err := section(read(unpack(pkg), "package/Package.swift"))
		if err != nil {
			t.Fatal(err)
		}
		sections = append(sections, part.Section)
	}
	wanted := "#if os(macOS)\n" + sections[0] + "#elseif os(Linux)\n" + sections[1] + "#else\n#error(\"This Nucleus SDK supports macOS and Linux\")\n#endif\n"
	if !strings.Contains(manifest, wanted) {
		t.Errorf("the version's manifest does not give each platform its package's section:\n%s", manifest)
	}
	// The sources are the union of the packages', and nothing a slice held
	// in place for a local consumer.
	for name, text := range map[string]string{
		"package/README.md": "Nucleus\n", "package/Sources/Wayland/Client.swift": "// client\n",
	} {
		if got := read(release, name); got != text {
			t.Errorf("%s holds %q", name, got)
		}
	}
	// It holds the interfaces measured of each platform's own build.
	for _, owner := range []string{role.MacOS, role.Linux} {
		for _, mode := range contracts {
			measured, err := readContract(filepath.Join(release, "package", "abi", contractFile(owner, mode)))
			if err != nil || string(measured) != owner+" "+mode {
				t.Errorf("the version records the %s %s as %q: %v", owner, mode, measured, err)
			}
		}
	}
	for _, bundle := range []string{sdk.MacOS.Bundle, sdk.Linux.Bundle} {
		if _, err := os.Stat(filepath.Join(release, "package", bundle)); err == nil {
			t.Errorf("the version carries the in-place binary %s", bundle)
		}
	}
	// Every download is the file its package published, under the same
	// release, in the packages' order.
	joined := record(release)
	var published []Asset
	for _, pkg := range []string{macOS, linux} {
		root := unpack(pkg)
		for _, asset := range record(root).Assets {
			published = append(published, asset)
			if read(release, asset.Name) != read(root, asset.Name) {
				t.Errorf("%s is not the download its package published", asset.Name)
			}
		}
	}
	if !slices.Equal(joined.Assets, published) || len(published) != 4 {
		t.Errorf("the version records %v, and the packages published %v", joined.Assets, published)
	}
	// Each package's binaries share one release, apart from the other's.
	tags := map[string]int{}
	for _, asset := range published {
		tags[asset.Tag]++
	}
	if len(tags) != 2 || slices.Contains(slices.Collect(maps.Values(tags)), 1) {
		t.Errorf("the packages' downloads are spread over the releases %v", tags)
	}
	if joined.DocsVersionPlaceholder == "" || read(release, DocsAsset) == "" {
		t.Error("the version carries no documentation")
	}
	if want := []string{"LICENSE", "Package.swift", "README.md", "Sources", "abi"}; !slices.Equal(joined.PackageEntries, want) {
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
		return map[string]string{"sdk.package.macos": macOS, "sdk.package.linux": linux, member: pkg}
	}
	write := func(path, text string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(text), 0644); err != nil {
			t.Fatal(err)
		}
	}
	refused("a shared path the packages disagree on", replacing("sdk.package.linux", altered(t, linux, func(root string) {
		write(filepath.Join(root, "package/README.md"), "Nucleus for Linux\n")
	})), order, site, "the packages disagree on README.md")
	refused("a platform two packages declare", map[string]string{"sdk.package.macos": macOS, "sdk.package.linux": macOS}, order, site,
		"another package already declares macOS")
	refused("a download that is not the bytes its record names", replacing("sdk.package.macos", altered(t, macOS, func(root string) {
		write(filepath.Join(root, "Nucleus.xcframework.zip"), "another build")
	})), order, site, "Nucleus.xcframework.zip is not the download its record names")
	refused("a download recorded under another release", replacing("sdk.package.macos", altered(t, macOS, func(root string) {
		changed := record(root)
		changed.Assets[0].Tag = "binaries-macos-earlier"
		data, err := json.Marshal(changed)
		if err != nil {
			t.Fatal(err)
		}
		write(filepath.Join(root, RecordFile), string(data))
	})), order, site, "from the release its record names")
	refused("an entry its record leaves out", replacing("sdk.package.linux", altered(t, linux, func(root string) {
		write(filepath.Join(root, "Extra.artifactbundle.zip"), "unrecorded")
	})), order, site, "it carries Extra.artifactbundle.zip, which its record does not name")
	refused("a manifest of several platforms", replacing("sdk.package.linux", altered(t, linux, func(root string) {
		write(filepath.Join(root, "package/Package.swift"), manifest)
	})), order, site, "its manifest is not one platform's section")
	refused("missing documentation", packages, order, "", "sdk.docs has no product")
}
