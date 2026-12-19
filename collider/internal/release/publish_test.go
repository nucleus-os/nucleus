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
	"slices"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
)

// The release for every platform is published as the next version from the
// exact archive its digest names. One release is one version: a retry, and
// a publication interrupted after its tag, name the version that already
// exposes the tree. A damaged or incomplete archive advances nothing.
func TestPublication(t *testing.T) {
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
	write("stage/package/Package.swift", "first")
	write("stage/package/.hidden", "keep")
	if err := compress(site, filepath.Join(stage, DocsAsset)); err != nil {
		t.Fatal(err)
	}
	record := Record{Repository: sdk.Repository, DocsVersionPlaceholder: "VERSION", PackageEntries: []string{"Package.swift", ".hidden"}}
	for _, platform := range []sdk.Platform{sdk.MacOS, sdk.Linux} {
		name := platform.Asset()
		write("stage/"+name, name)
		sum, err := sdk.SHA256File(filepath.Join(stage, name))
		if err != nil {
			t.Fatal(err)
		}
		record.Assets = append(record.Assets, Asset{name, platform.AssetTag(map[string]string{name: sum}), sum})
	}
	data, err := json.Marshal(record)
	if err != nil {
		t.Fatal(err)
	}
	write("stage/"+RecordFile, string(data))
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
	publish := func(named, want string, succeeds bool) (map[string]string, string) {
		t.Helper()
		release := filepath.Join(root, "release.tar")
		if err := archive.Write(stage, release); err != nil {
			t.Fatal(err)
		}
		digest, err := sdk.SHA256File(release)
		if err != nil {
			t.Fatal(err)
		}
		if named == "" {
			named = digest
		}
		if err := os.WriteFile(outputs, nil, 0644); err != nil {
			t.Fatal(err)
		}
		cmd := exec.CommandContext(t.Context(), "python3", "-I", "../../../tools/publish-nucleus-sdk.py", release,
			"--revision", strings.Repeat("a", 40), "--digest", "sha256:"+named, "--changes", comparison, "--skip-releases", "--remote", repo)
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
	first, digest := publish("", "published 0.1.0", true)
	exposes(first, "0.1.0")
	if message := git("cat-file", "-p", "refs/tags/0.1.0"); !strings.Contains(message, "Release: sha256:"+digest) ||
		!strings.Contains(message, "nucleus-os/nucleus@"+strings.Repeat("a", 40)) {
		t.Fatalf("the version does not record its release and source:\n%s", message)
	}
	// A retry publishes nothing and names the same version.
	before := git("show-ref")
	retried, _ := publish("", "unchanged since 0.1.0", true)
	exposes(retried, "0.1.0")
	if git("show-ref") != before || git("show", "0.1.0:.hidden") != "keep" {
		t.Fatal("retry changed publication")
	}
	write("stage/package/Package.swift", "second")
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
	publish("", "was compared with no version, and the newest is 0.1.0", false)
	if git("show-ref") != before {
		t.Fatal("a release compared with another version advanced the remote")
	}
	compared(`{"follows": "0.1.0", "breaks": ["class Spacer has been removed"], "commits": []}`)
	// A publication that stops after its tag is completed by the next,
	// under the same version: the tree is exposed once.
	hook := filepath.Join(repo, "hooks", "pre-receive")
	if err := os.WriteFile(hook, []byte("#!/bin/sh\nwhile read old new ref; do [ \"$ref\" = refs/heads/gh-pages ] && exit 1; done\nexit 0\n"), 0755); err != nil {
		t.Fatal(err)
	}
	publish("", "published 0.2.0", false)
	if git("show", "0.2.0:Package.swift") != "second" {
		t.Fatal("version did not advance")
	}
	if err := os.Remove(hook); err != nil {
		t.Fatal(err)
	}
	interrupted := git("for-each-ref", "refs/tags", "refs/heads/main")
	completed, _ := publish("", "unchanged since 0.2.0", true)
	exposes(completed, "0.2.0")
	if git("for-each-ref", "refs/tags", "refs/heads/main") != interrupted {
		t.Fatal("completing an interrupted publication published again")
	}
	const broke = "Breaks 0.1.0:\n\n- class Spacer has been removed\n"
	if message := git("cat-file", "-p", "refs/tags/0.2.0"); !strings.Contains(message, broke) {
		t.Fatalf("the version does not list what it breaks:\n%s", message)
	}
	// A release that breaks nothing advances the patch alone. A file or a
	// directory it no longer carries leaves the version, and stays in the
	// versions before it.
	write("stage/package/Sources/Layout/Grid.swift", "grid")
	write("stage/package/Sources/Layout.swift", "layout")
	compared(`{"follows": "0.2.0", "breaks": [], "commits": [{"revision": "` + strings.Repeat("b", 40) + `", "title": "Add a grid"}]}`)
	added, _ := publish("", "published 0.2.1", true)
	exposes(added, "0.2.1")
	const changed = "Changes since 0.2.0:\n\n- Add a grid (nucleus-os/nucleus@bbbbbbbbbbbb)\n"
	if message := git("cat-file", "-p", "refs/tags/0.2.1"); strings.Contains(message, "Breaks") || !strings.Contains(message, changed) {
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
	write("stage/"+RecordFile, string(data))
	compared(`{"follows": "0.2.1", "breaks": [], "commits": []}`)
	removed, _ := publish("", "published 0.2.2", true)
	exposes(removed, "0.2.2")
	if files := git("ls-tree", "-r", "--name-only", "0.2.2"); files != "Package.swift\nSources/Layout.swift" {
		t.Fatalf("the version still carries what its package removed:\n%s", files)
	}
	if git("show", "0.2.1:Sources/Layout/Grid.swift") != "grid" {
		t.Fatal("a removal changed an earlier version")
	}
	// Versions are ordered by number: 0.2.10 follows 0.2.9.
	git("update-ref", "refs/tags/0.2.9", git("rev-parse", "0.2.1^{commit}"))
	git("update-ref", "refs/tags/0.2.10", git("rev-parse", "0.2.1^{commit}"))
	compared(`{"follows": "0.2.10", "breaks": ["class Layout has been removed"], "commits": []}`)
	next, _ := publish("", "published 0.3.0", true)
	exposes(next, "0.3.0")
	for _, tag := range []string{"0.1.0", "0.2.0", "0.2.1", "0.2.2", "0.3.0"} {
		if git("show", "gh-pages:"+tag+"/documentation/index.html") != "/"+tag+"/" {
			t.Fatal("bad site", tag)
		}
	}
}

// A platform's package is published under a tag its digest names, beside
// the versions and apart from them: it moves no branch, a retry and a later
// revision with the same bytes publish nothing, a tag that exists is never
// moved, and an interrupted publication is completed by the next.
func TestPlatformPublication(t *testing.T) {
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
	// packaged assembles one platform's package archive, as sdk.package
	// exports it, and returns the archive with its digest.
	packaged := func(name string, platform sdk.Platform, manifest string) (string, string) {
		t.Helper()
		stage := filepath.Join(root, name)
		write := func(path, data string) {
			t.Helper()
			path = filepath.Join(stage, path)
			if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(path, []byte(data), 0644); err != nil {
				t.Fatal(err)
			}
		}
		write("package/Package.swift", manifest)
		write("package/.hidden", "keep")
		write(platform.Asset(), platform.Asset())
		sum, err := sdk.SHA256File(filepath.Join(stage, platform.Asset()))
		if err != nil {
			t.Fatal(err)
		}
		data, err := json.Marshal(Record{
			Repository: sdk.Repository, Assets: []Asset{{platform.Asset(), platform.AssetTag(map[string]string{platform.Asset(): sum}), sum}},
			PackageEntries: []string{"Package.swift", ".hidden"},
		})
		if err != nil {
			t.Fatal(err)
		}
		write(RecordFile, string(data))
		output := filepath.Join(root, name+".tar")
		if err := archive.Write(stage, output); err != nil {
			t.Fatal(err)
		}
		digest, err := sdk.SHA256File(output)
		if err != nil {
			t.Fatal(err)
		}
		return output, digest
	}
	t.Setenv("GITHUB_OUTPUT", "")
	t.Setenv("GITHUB_STEP_SUMMARY", "")
	run := func(archive, target, digest, revision string) (string, error) {
		cmd := exec.CommandContext(t.Context(), "python3", "-I", "../../../tools/publish-nucleus-sdk.py", archive,
			"--revision", strings.Repeat(revision, 40), "--platform", target, "--digest", "sha256:"+digest, "--skip-releases", "--remote", repo)
		out, err := cmd.CombinedOutput()
		return string(out), err
	}
	publish := func(archive, target, digest, revision, want string, succeeds bool) {
		t.Helper()
		if out, err := run(archive, target, digest, revision); (err == nil) != succeeds || !strings.Contains(out, want) {
			t.Fatalf("%v: %s", err, out)
		}
	}
	linux, linuxDigest := packaged("linux", sdk.Linux, "linux manifest")
	tag := "platform/linux-x86_64/" + linuxDigest

	// An archive that is not the bytes the digest names publishes nothing,
	// and neither does a target no package is published for.
	publish(linux, "linux-x86_64", strings.Repeat("0", 64), "a", "is not the archive", false)
	publish(linux, "android-arm64", linuxDigest, "a", "no platform package is published for android-arm64", false)
	if git("for-each-ref") != "" {
		t.Fatal("a rejected package reached the remote")
	}

	// An interrupted publication leaves nothing public, and the retry
	// completes it.
	hook := filepath.Join(repo, "hooks", "pre-receive")
	if err := os.WriteFile(hook, []byte("#!/bin/sh\nexit 1\n"), 0755); err != nil {
		t.Fatal(err)
	}
	if out, err := run(linux, "linux-x86_64", linuxDigest, "a"); err == nil {
		t.Fatalf("a rejected push published: %s", out)
	}
	if git("for-each-ref") != "" {
		t.Fatal("an interrupted publication left a reference")
	}
	if err := os.Remove(hook); err != nil {
		t.Fatal(err)
	}
	publish(linux, "linux-x86_64", linuxDigest, "a", "published "+tag, true)
	message := git("cat-file", "-p", "refs/tags/"+tag)
	for _, want := range []string{"Target: linux-x86_64", "Package: sha256:" + linuxDigest, "Source: nucleus-os/nucleus@" + strings.Repeat("a", 40)} {
		if !strings.Contains(message, want) {
			t.Fatalf("the tag does not record %q:\n%s", want, message)
		}
	}
	// The tag holds the package tree alone, and no branch moved. The
	// repository has no main yet, so the commit has no parent.
	if git("show", tag+":Package.swift") != "linux manifest" || git("show", tag+":.hidden") != "keep" ||
		git("rev-list", "--count", tag) != "1" || git("for-each-ref", "refs/heads") != "" {
		t.Fatal("the platform tag is not a package of its own")
	}

	// A retry, and a later revision that assembled the same bytes, publish
	// nothing and name the same commit.
	before := git("show-ref")
	publish(linux, "linux-x86_64", linuxDigest, "b", "already published "+tag, true)
	if git("show-ref") != before {
		t.Fatal("a retry changed the publication")
	}

	// Both platforms publish at once, and the Linux package once more beside
	// them: each tag exists once, whoever exposed it.
	mac, macDigest := packaged("macos", sdk.MacOS, "macos manifest")
	changed, changedDigest := packaged("changed", sdk.Linux, "changed linux manifest")
	type attempt struct{ archive, target, digest string }
	attempts := []attempt{
		{mac, "macos-arm64", macDigest}, {mac, "macos-arm64", macDigest},
		{changed, "linux-x86_64", changedDigest}, {changed, "linux-x86_64", changedDigest}, {linux, "linux-x86_64", linuxDigest},
	}
	failures := make(chan string, len(attempts))
	for _, attempt := range attempts {
		go func() {
			if out, err := run(attempt.archive, attempt.target, attempt.digest, "c"); err != nil {
				failures <- out
				return
			}
			failures <- ""
		}()
	}
	for range attempts {
		if failure := <-failures; failure != "" {
			t.Fatalf("a simultaneous publication failed: %s", failure)
		}
	}
	refs := strings.Split(git("for-each-ref", "--format=%(refname)"), "\n")
	slices.Sort(refs)
	want := []string{"refs/tags/platform/linux-x86_64/" + changedDigest, "refs/tags/" + tag, "refs/tags/platform/macos-arm64/" + macDigest}
	slices.Sort(want)
	if !slices.Equal(refs, want) || git("rev-parse", "refs/tags/"+tag) != strings.Fields(before)[0] ||
		git("show", "platform/macos-arm64/"+macDigest+":Package.swift") != "macos manifest" {
		t.Fatalf("simultaneous publications left %v", refs)
	}

	// A tag that already names another tree is never moved.
	other, otherDigest := packaged("other", sdk.Linux, "another linux manifest")
	squatted := "platform/linux-x86_64/" + otherDigest
	git("update-ref", "refs/tags/"+squatted, git("rev-parse", tag+"^{commit}"))
	before = git("show-ref")
	publish(other, "linux-x86_64", otherDigest, "d", "a published reference never moves", false)
	if git("show-ref") != before {
		t.Fatal("a published reference moved")
	}
	git("update-ref", "-d", "refs/tags/"+squatted)

	// Versions are counted without the platform tags, and a version moves
	// none of them.
	unified := filepath.Join(root, "unified")
	if err := os.CopyFS(unified, os.DirFS(filepath.Join(root, "linux"))); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(unified, "site", "documentation"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(unified, "site", "documentation", "index.html"), []byte("/VERSION/"), 0644); err != nil {
		t.Fatal(err)
	}
	site := filepath.Join(root, "unified-site.tar")
	if err := archive.Write(filepath.Join(unified, "site"), site); err != nil {
		t.Fatal(err)
	}
	if err := compress(site, filepath.Join(unified, DocsAsset)); err != nil {
		t.Fatal(err)
	}
	if err := os.RemoveAll(filepath.Join(unified, "site")); err != nil {
		t.Fatal(err)
	}
	record, err := os.ReadFile(filepath.Join(unified, RecordFile))
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(unified, RecordFile), []byte(strings.Replace(string(record), `"docsVersionPlaceholder":""`, `"docsVersionPlaceholder":"VERSION"`, 1)), 0644); err != nil {
		t.Fatal(err)
	}
	platforms := git("for-each-ref", "refs/tags/platform")
	release := filepath.Join(root, "unified.tar")
	if err := archive.Write(unified, release); err != nil {
		t.Fatal(err)
	}
	releaseDigest, err := sdk.SHA256File(release)
	if err != nil {
		t.Fatal(err)
	}
	comparison := filepath.Join(root, "changes.json")
	if err := os.WriteFile(comparison, []byte(`{"follows": "", "breaks": [], "commits": []}`), 0644); err != nil {
		t.Fatal(err)
	}
	out, err := exec.CommandContext(t.Context(), "python3", "-I", "../../../tools/publish-nucleus-sdk.py", release,
		"--revision", strings.Repeat("e", 40), "--digest", "sha256:"+releaseDigest, "--changes", comparison, "--skip-releases", "--remote", repo).CombinedOutput()
	if err != nil || !strings.Contains(string(out), "published 0.1.0") {
		t.Fatalf("%v: %s", err, out)
	}
	if git("show", "0.1.0:Package.swift") != "linux manifest" || git("for-each-ref", "refs/tags/platform") != platforms {
		t.Fatal("a version and the platform tags disturbed each other")
	}

	// Once main exists, a platform's commit is a child of its tip, which
	// leaves main and the version where they were: the commit changes only
	// what its package changes from main, and never joins it.
	tip := git("rev-parse", "refs/heads/main")
	publish(other, "linux-x86_64", otherDigest, "f", "published "+squatted, true)
	if git("rev-parse", squatted+"^{commit}^") != tip || git("rev-parse", "refs/heads/main") != tip ||
		git("rev-parse", "0.1.0^{commit}") != tip || git("show", squatted+":Package.swift") != "another linux manifest" {
		t.Fatal("a platform's commit is not a child of main that leaves main alone")
	}
	if changed := git("diff", "--name-only", tip, squatted); changed != "Package.swift" {
		t.Fatalf("the platform's commit changes %q from main", changed)
	}
}

// One GitHub release carries a version's notes and every platform's
// downloads. A publisher that stopped while it uploaded them left a draft,
// which the next completes with what it lacks and publishes. The notes show
// declarations and titles as they are written: Markdown formats none of it,
// and an attribute notifies no account.
func TestAVersionHasOneRelease(t *testing.T) {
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
record = {"repository": "nucleus-os/nucleus-sdk", "assets": [{"name": "Nucleus.xcframework.zip"}, {"name": "NucleusSkiaLinux.artifactbundle.zip"}]}
publisher.ensure_version_release(record, pathlib.Path("/bundle"), "0.2.0", sys.argv[2], "token")`
	const message = "Nucleus SDK 0.2.0\n\nBreaks 0.1.0:\n\n- func Grid.row<Value>(_:) has been removed\n\n" +
		"Changes since 0.1.0:\n\n- Use @inline in `the_solver` (nucleus-os/nucleus@bbbbbbbbbbbb)\n"
	released := func(existing string) string {
		t.Helper()
		_ = os.Remove(filepath.Join(dir, "calls"))
		_ = os.Remove(filepath.Join(dir, "release"))
		if existing != "" {
			if err := os.WriteFile(filepath.Join(dir, "release"), []byte(existing), 0644); err != nil {
				t.Fatal(err)
			}
		}
		cmd := exec.CommandContext(t.Context(), "python3", "-I", "-c", publish, "../../../tools/publish-nucleus-sdk.py", message)
		cmd.Env = append(os.Environ(), "PATH="+dir+":"+os.Getenv("PATH"), "GH_STATE="+dir)
		if output, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("%v: %s", err, output)
		}
		calls, err := os.ReadFile(filepath.Join(dir, "calls"))
		if err != nil {
			t.Fatal(err)
		}
		return string(calls)
	}

	const apple, skia = "/bundle/Nucleus.xcframework.zip\n", "/bundle/NucleusSkiaLinux.artifactbundle.zip\n"
	created := released("")
	for _, want := range []string{
		"release\ncreate\n0.2.0\n" + apple + skia, "--verify-tag\n", "--latest\n", `.upToNextMinor(from: "0.2.0")`,
		`- func Grid.row\<Value>(\_:) has been removed`, "- Use `@inline` in `the_solver` (nucleus-os/nucleus@bbbbbbbbbbbb)\n",
	} {
		if !strings.Contains(created, want) {
			t.Errorf("the release is created without %q:\n%s", want, created)
		}
	}
	completed := released(`{"isDraft": true, "assets": [{"name": "Nucleus.xcframework.zip"}]}`)
	if !strings.Contains(completed, "release\nupload\n0.2.0\n"+skia+"--repo\n") || !strings.Contains(completed, "release\nedit\n0.2.0\n--draft=false\n") ||
		strings.Contains(completed, "create\n") {
		t.Errorf("an interrupted release is completed by:\n%s", completed)
	}
	whole := released(`{"isDraft": false, "assets": [{"name": "Nucleus.xcframework.zip"}, {"name": "NucleusSkiaLinux.artifactbundle.zip"}]}`)
	if strings.Count(whole, "release\n") != 1 {
		t.Errorf("a complete release is changed by:\n%s", whole)
	}
}

// A release's download answers 404 for a moment after the release is
// published. The publisher asks again for an asset that is not there yet
// and verifies what is then served; any other answer fails at once.
func TestPublishedAssetIsAwaited(t *testing.T) {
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
			"../../../tools/publish-nucleus-sdk.py", server.URL+path).CombinedOutput()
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
