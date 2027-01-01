package release

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidapp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
)

// The release for every platform is published as the next version from the
// exact archive its digest names. One release is one version: a retry, and
// a publication interrupted after its tag, name the version that already
// exposes the tree. A damaged or incomplete archive advances nothing.
func TestPublication(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Linux delivers the SDK")
	}
	root := t.TempDir()
	repo := filepath.Join(root, "remote.git")
	git := func(args ...string) string {
		t.Helper()
		output, err := exec.CommandContext(t.Context(), "git", append([]string{"--git-dir", repo}, args...)...).CombinedOutput()
		if err != nil {
			t.Fatalf("%v: %s", err, output)
		}
		return strings.TrimSpace(string(output))
	}
	git("init", "--bare", "--initial-branch=main")
	stage := filepath.Join(root, "stage")
	write := func(path, data string) {
		t.Helper()
		path = filepath.Join(root, path)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(data), 0644); err != nil {
			t.Fatal(err)
		}
	}
	write("site/documentation/index.html", "/VERSION/")
	site := filepath.Join(root, "site.tar")
	if err := archive.Write(filepath.Join(root, "site"), site); err != nil {
		t.Fatal(err)
	}
	// The manifest downloads each platform's binary from the release of the
	// version that carries it.
	manifest := func(text, version string) string {
		for _, platform := range []sdk.Platform{sdk.MacOS, sdk.Linux} {
			text += "\nhttps://github.com/" + sdkformat.Repository + "/releases/download/" + version + "/" + platform.Asset()
		}
		// Linux downloads the shader compiler too, which is no platform.
		text += "\nhttps://github.com/" + sdkformat.Repository + "/releases/download/" + version + "/" + sdk.Slang.Asset()
		return text
	}
	write("stage/package/Package.swift", manifest("first", "VERSION"))
	write("stage/package/.hidden", "keep")
	if err := compress(site, filepath.Join(stage, DocsAsset)); err != nil {
		t.Fatal(err)
	}
	record := sdkformat.Record{Repository: sdkformat.Repository, VersionPlaceholder: "VERSION", PackageEntries: []string{"Package.swift", ".hidden"}}
	for _, platform := range []sdk.Platform{sdk.MacOS, sdk.Linux, sdk.Slang} {
		name := platform.Asset()
		write("stage/"+name, name)
		sum, err := sdkformat.SHA256File(filepath.Join(stage, name))
		if err != nil {
			t.Fatal(err)
		}
		record.Assets = append(record.Assets, sdkformat.Asset{Name: name, Checksum: sum, Platform: platform.OS})
	}
	data, err := json.Marshal(record)
	if err != nil {
		t.Fatal(err)
	}
	write("stage/"+sdkformat.RecordFile, string(data))
	outputs := filepath.Join(root, "outputs")
	t.Setenv("GITHUB_OUTPUT", outputs)
	t.Setenv("GITHUB_STEP_SUMMARY", "")
	// publish archives the staged release and publishes it under its own
	// digest, or under named when the test gives another. The publisher
	// must say want, and end as succeeds says. It returns the step's
	// outputs and the digest of the archive.
	comparison := filepath.Join(root, "changes.json")
	compared := func(text string) {
		t.Helper()
		if err := os.WriteFile(comparison, []byte(text), 0644); err != nil {
			t.Fatal(err)
		}
	}
	compared(`{"follows": "", "breaks": [], "commits": []}`)
	numbered := []string{"--changes", comparison}
	kind := numbered
	publish := func(named, want string, succeeds bool) (map[string]string, string) {
		t.Helper()
		release := filepath.Join(root, "release.tar")
		if err := archive.Write(stage, release); err != nil {
			t.Fatal(err)
		}
		digest, err := sdkformat.SHA256File(release)
		if err != nil {
			t.Fatal(err)
		}
		if named == "" {
			named = digest
		}
		if err := os.WriteFile(outputs, nil, 0644); err != nil {
			t.Fatal(err)
		}
		cmd := exec.CommandContext(t.Context(), "python3", append([]string{"-I", "../../../tools/publish-bitmeadow-sdk.py", release,
			"--revision", strings.Repeat("a", 40), "--digest", "sha256:" + named, "--skip-releases", "--remote", repo}, kind...)...)
		out, err := cmd.CombinedOutput()
		if (err == nil) != succeeds || !strings.Contains(string(out), want) {
			t.Fatalf("%v: %s", err, out)
		}
		written, err := os.ReadFile(outputs)
		if err != nil {
			t.Fatal(err)
		}
		values := map[string]string{}
		for line := range strings.Lines(string(written)) {
			if name, value, ok := strings.Cut(strings.TrimSpace(line), "="); ok {
				values[name] = value
			}
		}
		return values, digest
	}
	exposes := func(values map[string]string, version string) {
		t.Helper()
		if values["version"] != version || values["commit"] != git("rev-parse", version+"^{commit}") {
			t.Fatalf("the publication names %v, want %s at its commit", values, version)
		}
	}

	// An archive that is not the bytes the digest names publishes nothing.
	publish(strings.Repeat("0", 64), "is not the archive", false)
	if git("for-each-ref") != "" {
		t.Fatal("a rejected release reached the remote")
	}
	// The commit and the tag become public together or not at all.
	hook := filepath.Join(repo, "hooks", "pre-receive")
	refuse := func(ref string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(hook), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(hook, []byte("#!/bin/sh\nwhile read old new ref; do [ \"$ref\" = "+ref+" ] && exit 1; done\nexit 0\n"), 0755); err != nil {
			t.Fatal(err)
		}
	}
	accept := func() {
		t.Helper()
		if err := os.Remove(hook); err != nil {
			t.Fatal(err)
		}
	}
	refuse("refs/tags/0.0.1")
	publish("", "", false)
	if git("for-each-ref") != "" {
		t.Fatal("a version without its tag reached the remote")
	}
	accept()
	first, digest := publish("", "published 0.0.1", true)
	exposes(first, "0.0.1")
	if text := git("show", "0.0.1:Package.swift"); text != manifest("first", "0.0.1") {
		t.Fatalf("the version does not download from its own release:\n%s", text)
	}
	if message := git("cat-file", "-p", "refs/tags/0.0.1"); !strings.Contains(message, "Release: sha256:"+digest) ||
		!strings.Contains(message, "bitmeadowhq/bitmeadow@"+strings.Repeat("a", 40)) {
		t.Fatalf("the version does not record its release and source:\n%s", message)
	}
	// A retry publishes nothing and names the same version.
	before := git("show-ref")
	retried, _ := publish("", "unchanged since 0.0.1", true)
	exposes(retried, "0.0.1")
	if git("show-ref") != before || git("show", "0.0.1:.hidden") != "keep" {
		t.Fatal("retry changed publication")
	}
	// A manifest that downloads a binary from elsewhere is no version.
	write("stage/package/Package.swift", manifest("second", "0.0.1"))
	publish("", "does not download each asset from the version's release", false)
	if git("show-ref") != before {
		t.Fatal("a manifest of another version's downloads advanced the remote")
	}
	write("stage/package/Package.swift", manifest("second", "VERSION"))
	write("stage/"+sdk.Linux.Asset(), "bad")
	publish("", "does not match release.json", false)
	if git("show-ref") != before {
		t.Fatal("damaged asset advanced remote")
	}
	write("stage/"+sdk.Linux.Asset(), sdk.Linux.Asset())
	// A release without its documentation is no version.
	if err := os.Rename(filepath.Join(stage, DocsAsset), filepath.Join(root, DocsAsset)); err != nil {
		t.Fatal(err)
	}
	publish("", "the release carries no documentation", false)
	if git("show-ref") != before {
		t.Fatal("a release without documentation advanced the remote")
	}
	if err := os.Rename(filepath.Join(root, DocsAsset), filepath.Join(stage, DocsAsset)); err != nil {
		t.Fatal(err)
	}
	// A release judged against another version than the newest would take
	// the wrong number.
	publish("", "was compared with no version, and the newest is 0.0.1", false)
	if git("show-ref") != before {
		t.Fatal("a release compared with another version advanced the remote")
	}
	compared(`{"follows": "0.0.1", "breaks": ["class Spacer has been removed"], "commits": []}`)
	// Before 0.1 a release that breaks the API advances the patch.
	// A publication that stops after its tag is completed by the next,
	// under the same version: the tree is exposed once.
	refuse("refs/heads/gh-pages")
	publish("", "published 0.0.2", false)
	if git("show", "0.0.2:Package.swift") != manifest("second", "0.0.2") {
		t.Fatal("version did not advance")
	}
	accept()
	interrupted := git("for-each-ref", "refs/tags", "refs/heads/main")
	completed, _ := publish("", "unchanged since 0.0.2", true)
	exposes(completed, "0.0.2")
	if git("for-each-ref", "refs/tags", "refs/heads/main") != interrupted {
		t.Fatal("completing an interrupted publication published again")
	}
	const broke = "Breaks 0.0.1:\n\n- class Spacer has been removed\n"
	if message := git("cat-file", "-p", "refs/tags/0.0.2"); !strings.Contains(message, broke) {
		t.Fatalf("the version does not list what it breaks:\n%s", message)
	}
	// A compatible release advances the patch too. A file or a
	// directory it no longer carries leaves the version, and stays in the
	// versions before it.
	write("stage/package/Sources/Layout/Grid.swift", "grid")
	write("stage/package/Sources/Layout.swift", "layout")
	compared(`{"follows": "0.0.2", "breaks": [], "commits": [{"revision": "` + strings.Repeat("b", 40) + `", "title": "Add a grid"}]}`)
	added, _ := publish("", "published 0.0.3", true)
	exposes(added, "0.0.3")
	const changed = "Changes since 0.0.2:\n\n- Add a grid (bitmeadowhq/bitmeadow@bbbbbbbbbbbb)\n"
	if message := git("cat-file", "-p", "refs/tags/0.0.3"); strings.Contains(message, "Breaks") || !strings.Contains(message, changed) {
		t.Fatalf("a compatible version does not list its changes alone:\n%s", message)
	}
	for _, path := range []string{"Sources/Layout", ".hidden"} {
		if err := os.RemoveAll(filepath.Join(stage, "package", path)); err != nil {
			t.Fatal(err)
		}
	}
	record.PackageEntries = []string{"Package.swift", "Sources"}
	if data, err = json.Marshal(record); err != nil {
		t.Fatal(err)
	}
	write("stage/"+sdkformat.RecordFile, string(data))
	compared(`{"follows": "0.0.3", "breaks": [], "commits": []}`)
	removed, _ := publish("", "published 0.0.4", true)
	exposes(removed, "0.0.4")
	if files := git("ls-tree", "-r", "--name-only", "0.0.4"); files != "Package.swift\nSources/Layout.swift" {
		t.Fatalf("the version still carries what its package removed:\n%s", files)
	}
	if git("show", "0.0.3:Sources/Layout/Grid.swift") != "grid" {
		t.Fatal("a removal changed an earlier version")
	}
	// A preview is its own tag, before the version after the latest, and
	// moves no branch: neither the versions nor the documentation.
	branches := git("for-each-ref", "refs/heads")
	preview := func(name, want string, succeeds bool) map[string]string {
		t.Helper()
		kind = []string{"--preview", name, "--pull-request", "7"}
		defer func() { kind = numbered }()
		values, _ := publish("", want, succeeds)
		if git("for-each-ref", "refs/heads") != branches {
			t.Fatalf("the preview %s moved a branch", name)
		}
		return values
	}
	exposes(preview("gestures", "published 0.0.5-gestures.1", true), "0.0.5-gestures.1")
	if message := git("cat-file", "-p", "refs/tags/0.0.5-gestures.1"); !strings.Contains(message, "unmerged work in bitmeadowhq/bitmeadow#7") {
		t.Fatalf("the preview does not say what it is:\n%s", message)
	}
	if text := git("show", "0.0.5-gestures.1:Package.swift"); text != manifest("second", "0.0.5-gestures.1") {
		t.Fatalf("the preview does not download from its own release:\n%s", text)
	}
	// The same tree is one preview, a changed one the next, and each name
	// counts alone.
	exposes(preview("gestures", "unchanged since 0.0.5-gestures.1", true), "0.0.5-gestures.1")
	write("stage/package/Sources/Layout.swift", "pinch")
	for _, number := range []string{"2", "10"} {
		git("update-ref", "refs/tags/0.0.5-gestures."+number, git("rev-parse", "0.0.3^{commit}"))
	}
	exposes(preview("gestures", "published 0.0.5-gestures.11", true), "0.0.5-gestures.11")
	exposes(preview("gestures-again", "published 0.0.5-gestures-again.1", true), "0.0.5-gestures-again.1")
	for _, name := range []string{"Gestures", "7", "a..b", "a-", "", strings.Repeat("a", 41)} {
		preview(name, "a preview's name is", false)
	}
	// The next version takes the number the previews came before.
	compared(`{"follows": "0.0.4", "breaks": [], "commits": []}`)
	merged, _ := publish("", "published 0.0.5", true)
	exposes(merged, "0.0.5")
	// Versions are ordered by number: 0.0.10 follows 0.0.9.
	older := git("rev-parse", "0.0.3^{commit}")
	git("update-ref", "refs/tags/0.0.9", older)
	git("update-ref", "refs/tags/0.0.10", older)
	compared(`{"follows": "0.0.10", "breaks": ["class Layout has been removed"], "commits": []}`)
	next, _ := publish("", "published 0.0.11", true)
	exposes(next, "0.0.11")
	// From 0.1 on a break advances the minor, and nothing else does.
	git("update-ref", "refs/tags/0.1.0", older)
	compared(`{"follows": "0.1.0", "breaks": [], "commits": []}`)
	compatible, _ := publish("", "published 0.1.1", true)
	exposes(compatible, "0.1.1")
	git("update-ref", "refs/tags/0.1.2", older)
	compared(`{"follows": "0.1.2", "breaks": ["class Layout has been removed"], "commits": []}`)
	breaking, _ := publish("", "published 0.2.0", true)
	exposes(breaking, "0.2.0")
	// Android adds a Git descriptor and a download without introducing
	// another SwiftPM binary target or changing the desktop manifest.
	const android = androidapp.BundleName + ".zip"
	const descriptor = "stage/package/" + androidapp.DescriptorName
	write(androidapp.BundleName+"/android-sdk.json", "{}")
	path := filepath.Join(stage, android)
	if err := archive.WriteZip(filepath.Join(root, androidapp.BundleName), path); err != nil {
		t.Fatal(err)
	}
	desc, err := androidapp.Describe(path, []byte("{}"))
	if err != nil {
		t.Fatal(err)
	}
	sum, err := sdkformat.SHA256File(path)
	if err != nil {
		t.Fatal(err)
	}
	compared(`{"follows": "0.2.0", "breaks": [], "commits": []}`)
	write(descriptor, string(desc))
	publish("", "one descriptor and one archive", false)
	record.PackageEntries = append(record.PackageEntries, androidapp.DescriptorName)
	record.Assets = append(record.Assets, sdkformat.Asset{Name: android, Checksum: sum, Platform: "Android", Descriptor: androidapp.DescriptorName})
	data, err = json.Marshal(record)
	if err != nil {
		t.Fatal(err)
	}
	write("stage/"+sdkformat.RecordFile, string(data))
	write(descriptor, "{}")
	publish("", "Android descriptor does not match", false)
	write(descriptor, string(desc))
	const web = "BitmeadowWeb-wasm32.tar.gz"
	const webDescriptor = "stage/package/BitmeadowWeb.json"
	write("stage/"+web, "browser download")
	webSum, err := sdkformat.SHA256File(filepath.Join(stage, web))
	if err != nil {
		t.Fatal(err)
	}
	androidRecord := string(data)
	record.PackageEntries = append(record.PackageEntries, "BitmeadowWeb.json")
	record.Assets = append(record.Assets, sdkformat.Asset{Name: web, Checksum: webSum, Platform: "Web", Descriptor: "BitmeadowWeb.json"})
	data, err = json.Marshal(record)
	if err != nil {
		t.Fatal(err)
	}
	write("stage/"+sdkformat.RecordFile, string(data))
	write(webDescriptor, "{}")
	publish("", "Web descriptor does not match", false)
	webJSON := `{"asset":"` + web + `","sha256":"` + webSum + `"}`
	write(webDescriptor, webJSON)
	withAndroid, _ := publish("", "published 0.2.1", true)
	exposes(withAndroid, "0.2.1")
	if git("show", "0.2.1:"+androidapp.DescriptorName) != string(desc) {
		t.Fatal("SDK tag lost the Android descriptor")
	}
	if git("show", "0.2.1:BitmeadowWeb.json") != webJSON {
		t.Fatal("SDK tag lost the Web descriptor")
	}
	write("stage/"+sdkformat.RecordFile, androidRecord)
	for _, file := range []string{filepath.Join(stage, web), filepath.Join(root, webDescriptor)} {
		if err := os.Remove(file); err != nil {
			t.Fatal(err)
		}
	}
	publish("", "this release drops Web, which the latest SDK includes", false)
	record.PackageEntries = record.PackageEntries[:len(record.PackageEntries)-2]
	record.Assets = record.Assets[:len(record.Assets)-2]
	data, err = json.Marshal(record)
	if err != nil {
		t.Fatal(err)
	}
	write("stage/"+sdkformat.RecordFile, string(data))
	for _, file := range []string{path, filepath.Join(root, descriptor)} {
		if err := os.Remove(file); err != nil {
			t.Fatal(err)
		}
	}
	publish("", "this release drops Android, Web, which the latest SDK includes", false)
	// A platform the record says it leaves out may go, one SwiftPM builds
	// for as well as one the CLI installs, and the next version may stay
	// without it.
	compared(`{"follows": "0.2.1", "breaks": [], "commits": []}`)
	record.Without = []sdkformat.Omission{{Platform: "Android", Reason: "no machine"}, {Platform: "Web", Reason: "no machine"}}
	record.Assets = slices.DeleteFunc(record.Assets, func(asset sdkformat.Asset) bool { return asset.Platform == sdk.MacOS.OS })
	alone := "Linux alone"
	for _, platform := range []sdk.Platform{sdk.Linux, sdk.Slang} {
		alone += "\nhttps://github.com/" + sdkformat.Repository + "/releases/download/VERSION/" + platform.Asset()
	}
	write("stage/package/Package.swift", alone)
	recorded := func() {
		t.Helper()
		data, err := json.Marshal(record)
		if err != nil {
			t.Fatal(err)
		}
		write("stage/"+sdkformat.RecordFile, string(data))
	}
	recorded()
	publish("", "this release drops MacOS, which the latest SDK includes", false)
	record.Without = append(record.Without, sdkformat.Omission{Platform: sdk.MacOS.OS, Reason: "no machine", Newest: "0.2.1"})
	recorded()
	without, _ := publish("", "published 0.2.2", true)
	exposes(without, "0.2.2")
	told := git("log", "-1", "--format=%B", "0.2.2")
	for _, line := range []string{"Platforms:\n\n- Linux\n", "- Without macOS: no machine. The newest version that includes it is 0.2.1\n", "- Without Web: no machine. No version includes it yet\n"} {
		if !strings.Contains(told, line) {
			t.Errorf("the version's notes lack %q:\n%s", line, told)
		}
	}
	if strings.Contains(git("log", "-1", "--format=%B", "0.2.1"), "Without") {
		t.Error("a complete version names a platform it leaves out")
	}
	if added := git("log", "-1", "--format=%B", "0.2.1"); !strings.Contains(added, "- New since 0.2.0: Android, Web\n") {
		t.Errorf("the version that adds platforms does not say so:\n%s", added)
	}
	// The site keeps the five newest versions.
	for _, tag := range []string{"0.0.11", "0.1.1", "0.2.0", "0.2.1", "0.2.2"} {
		if git("show", "gh-pages:"+tag+"/documentation/index.html") != "/"+tag+"/" {
			t.Fatal("bad site", tag)
		}
	}
}

// One GitHub release carries a version's notes and every platform's
// downloads. It is drafted whole before the version's tag and published
// after it. A draft without a tag was interrupted, perhaps with another
// tree's downloads, so the next publication replaces it. The notes show
// declarations and titles as they are written: Markdown formats none of it,
// and an attribute notifies no account.
func TestAVersionHasOneRelease(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Linux delivers the SDK")
	}
	dir := t.TempDir()
	// The client answers a view with the file the test left and records
	// each call's arguments, one to a line.
	client := "#!/bin/sh\nprintf '%s\\n' \"$@\" >> \"$GH_STATE/calls\"\n[ \"$2\" != view ] || exec cat \"$GH_STATE/release\"\n"
	if err := os.WriteFile(filepath.Join(dir, "gh"), []byte(client), 0755); err != nil {
		t.Fatal(err)
	}
	const publish = `import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location("publisher", sys.argv[1])
publisher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publisher)
record = {"repository": "bitmeadowhq/bitmeadow-sdk", "assets": [
    {"name": "BitmeadowMacOS.xcframework.zip", "platform": "macOS"}, {"name": "BitmeadowLinux.xcframework.zip", "platform": "Linux"},
    {"name": "BitmeadowAndroid-arm64-v8a.zip", "platform": "Android"}]}
if sys.argv[3] == "draft":
    publisher.draft_release(record, pathlib.Path("/bundle"), "0.2.0", sys.argv[2], "token")
else:
    publisher.publish_release(record, "0.2.0", "token")`
	const message = "Bitmeadow SDK 0.2.0\n\nBreaks 0.1.0:\n\n- func Grid.row<Value>(_:) has been removed\n\n" +
		"Changes since 0.1.0:\n\n- Use @inline in `the_solver` (bitmeadowhq/bitmeadow@bbbbbbbbbbbb)\n"
	// released runs one step with the release GitHub has, and returns the
	// client's calls.
	released := func(step, existing string, succeeds bool) string {
		t.Helper()
		_ = os.Remove(filepath.Join(dir, "calls"))
		_ = os.Remove(filepath.Join(dir, "release"))
		if existing != "" {
			if err := os.WriteFile(filepath.Join(dir, "release"), []byte(existing), 0644); err != nil {
				t.Fatal(err)
			}
		}
		cmd := exec.CommandContext(t.Context(), "python3", "-I", "-c", publish, "../../../tools/publish-bitmeadow-sdk.py", message, step)
		cmd.Env = append(os.Environ(), "PATH="+dir+":"+os.Getenv("PATH"), "GH_STATE="+dir)
		if output, err := cmd.CombinedOutput(); (err == nil) != succeeds {
			t.Fatalf("%v: %s", err, output)
		}
		calls, err := os.ReadFile(filepath.Join(dir, "calls"))
		if err != nil {
			t.Fatal(err)
		}
		return string(calls)
	}

	const apple, linux = "/bundle/BitmeadowMacOS.xcframework.zip\n", "/bundle/BitmeadowLinux.xcframework.zip\n"
	const draft, public = `{"isDraft": true}`, `{"isDraft": false}`
	const create, remove, edit = "release\ncreate\n0.2.0\n", "release\ndelete\n0.2.0\n", "release\nedit\n0.2.0\n--draft=false\n--latest\n"
	created := released("draft", "", true)
	if strings.Contains(created, remove) {
		t.Errorf("a first draft replaces another:\n%s", created)
	}
	for _, want := range []string{
		create + apple + linux + "/bundle/BitmeadowAndroid-arm64-v8a.zip\n", "--draft\n",
		`.upToNextMinor(from: "0.2.0")`, "bitmeadow doctor --platform android --yes",
		`- func Grid.row\<Value>(\_:) has been removed`, "- Use `@inline` in `the_solver` (bitmeadowhq/bitmeadow@bbbbbbbbbbbb)\n",
	} {
		if !strings.Contains(created, want) {
			t.Errorf("the release is created without %q:\n%s", want, created)
		}
	}
	replaced := released("draft", draft, true)
	if removed, drafted := strings.Index(replaced, remove), strings.Index(replaced, create+apple+linux); removed < 0 || drafted < removed {
		t.Errorf("an interrupted draft is replaced by:\n%s", replaced)
	}
	// A public release without a tag is nothing a publication leaves.
	if refused := released("draft", public, false); strings.Contains(refused, remove) || strings.Contains(refused, create) {
		t.Errorf("a public release is changed by:\n%s", refused)
	}
	if published := released("publish", draft, true); !strings.Contains(published, edit) {
		t.Errorf("a draft is published by:\n%s", published)
	}
	if repeated := released("publish", public, true); strings.Contains(repeated, edit) {
		t.Errorf("a public release is published again by:\n%s", repeated)
	}
	released("publish", "", false)
}

// An application that follows a version's notes takes no version that may
// break it: before 0.1 any may.
func TestNotesRequireCompatibleVersions(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Linux delivers the SDK")
	}
	const render = `import importlib.util, sys
spec = importlib.util.spec_from_file_location("publisher", sys.argv[1])
publisher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publisher)
record = {"repository": "bitmeadowhq/bitmeadow-sdk", "assets": [{"name": "BitmeadowLinux.xcframework.zip", "platform": "Linux"}]}
notes = publisher.release_notes(record, sys.argv[2], "")
assert "bitmeadow doctor" not in notes
print(notes)`
	for version, want := range map[string]string{
		"0.0.2": `bitmeadow-sdk", exact: "0.0.2")`,
		"0.1.0": `bitmeadow-sdk", .upToNextMinor(from: "0.1.0"))`,
	} {
		output, err := exec.CommandContext(t.Context(), "python3", "-I", "-c", render, "../../../tools/publish-bitmeadow-sdk.py", version).CombinedOutput()
		if err != nil || !strings.Contains(string(output), want) {
			t.Errorf("the notes of %s lack %s: %v\n%s", version, want, err, output)
		}
	}
}

// A release's download answers 404 for a moment after the release is
// published. The publisher asks again for an asset that is not there yet
// and verifies what is then served; any other answer fails at once.
func TestPublishedAssetIsAwaited(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Linux delivers the SDK")
	}
	asset := []byte("an asset")
	var late, broken atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
		switch request.URL.Path {
		case "/late":
			if late.Add(1) <= 2 {
				http.NotFound(response, request)
				return
			}
			_, _ = response.Write(asset)
		default:
			broken.Add(1)
			http.Error(response, "unavailable", http.StatusInternalServerError)
		}
	}))
	defer server.Close()
	const read = `import importlib.util, sys
spec = importlib.util.spec_from_file_location("publisher", sys.argv[1])
publisher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publisher)
print(publisher.served(sys.argv[2]))`
	served := func(path string) (string, error) {
		output, err := exec.CommandContext(t.Context(), "python3", "-I", "-c", read,
			"../../../tools/publish-bitmeadow-sdk.py", server.URL+path).CombinedOutput()
		return strings.TrimSpace(string(output)), err
	}

	sum := sha256.Sum256(asset)
	if digest, err := served("/late"); err != nil || digest != hex.EncodeToString(sum[:]) || late.Load() != 3 {
		t.Fatalf("an asset served on the third request read as %q after %d requests: %v", digest, late.Load(), err)
	}
	if output, err := served("/broken"); err == nil || broken.Load() != 1 {
		t.Fatalf("a failing address was asked %d times: %s", broken.Load(), output)
	}
}
