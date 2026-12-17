package release

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
)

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
	if err := compress(site, filepath.Join(root, DocsAsset)); err != nil {
		t.Fatal(err)
	}
	write("package/Package.swift", "first")
	write("package/.hidden", "keep")
	record := Record{Repository: sdk.Repository, DocsVersionPlaceholder: "VERSION", PackageEntries: []string{"Package.swift", ".hidden"}}
	for _, platform := range []sdk.Platform{sdk.MacOS, sdk.Linux} {
		name := platform.Asset()
		write(name, name)
		sum, err := sdk.SHA256File(filepath.Join(root, name))
		if err != nil {
			t.Fatal(err)
		}
		record.Assets = append(record.Assets, Asset{name, platform.AssetTag(sum), sum})
	}
	data, err := json.Marshal(record)
	if err != nil {
		t.Fatal(err)
	}
	write(RecordFile, string(data))
	t.Setenv("GITHUB_OUTPUT", "")
	t.Setenv("GITHUB_STEP_SUMMARY", "")
	publish := func(failure string) {
		t.Helper()
		cmd := exec.CommandContext(t.Context(), "python3", "-I", "../../../tools/publish-nucleus-sdk.py", root, "--revision", strings.Repeat("a", 40), "--skip-releases", "--remote", repo)
		out, err := cmd.CombinedOutput()
		if (err == nil) != (failure == "") || !strings.Contains(string(out), failure) {
			t.Fatalf("%v: %s", err, out)
		}
	}
	publish("")
	before := git("show-ref")
	publish("")
	if git("show-ref") != before || git("show", "0.1.0:.hidden") != "keep" {
		t.Fatal("retry changed publication")
	}
	write("package/Package.swift", "second")
	write(sdk.Linux.Asset(), "bad")
	publish("does not match release.json")
	if git("show-ref") != before {
		t.Fatal("damaged asset advanced remote")
	}
	write(sdk.Linux.Asset(), sdk.Linux.Asset())
	publish("")
	if git("show", "0.2.0:Package.swift") != "second" {
		t.Fatal("version did not advance")
	}
	for _, tag := range []string{"0.1.0", "0.2.0"} {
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
			Repository: sdk.Repository, Assets: []Asset{{platform.Asset(), platform.AssetTag(sum), sum}},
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
			"--revision", strings.Repeat(revision, 40), "--platform", target, "--package-digest", "sha256:"+digest, "--skip-releases", "--remote", repo)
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
	publish(linux, "linux-x86_64", strings.Repeat("0", 64), "a", "is not the package", false)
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
	out, err := exec.CommandContext(t.Context(), "python3", "-I", "../../../tools/publish-nucleus-sdk.py", unified,
		"--revision", strings.Repeat("e", 40), "--skip-releases", "--remote", repo).CombinedOutput()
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
