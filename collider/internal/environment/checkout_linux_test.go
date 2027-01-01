package environment

import (
	"context"
	"errors"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
)

// fetched names the one file a planted origin is assembled from.
var fetched = strings.Repeat("f", 64)

// fetch puts the file a planted origin is assembled from in the account's
// downloads, as an assembly's fetch leaves it.
func fetch(t *testing.T) {
	t.Helper()
	downloads, err := cache.Open(acquire.Section)
	if err != nil {
		t.Fatal(err)
	}
	lease, err := downloads.Use(context.Background(), fetched,
		func(path string) bool { _, err := os.Stat(path); return err == nil },
		func(staging string) error { return os.WriteFile(staging, []byte("archive"), 0600) })
	if err != nil {
		t.Fatal(err)
	}
	lease.Release()
}

// fileKept reports whether the account's downloads hold that file.
func fileKept(t *testing.T) bool {
	t.Helper()
	downloads, err := cache.Open(acquire.Section)
	if err != nil {
		t.Fatal(err)
	}
	lease, found, err := downloads.Find(context.Background(), fetched, func(string) bool { return true })
	if err != nil {
		t.Fatal(err)
	}
	if found {
		lease.Release()
	}
	return found
}

// planted is an origin that writes the files it is given and is pinned to
// their contents. It counts its assemblies in assemblies, when given.
func planted(name string, files map[string]string, assemblies *int) Origin {
	return Origin{
		Name: name,
		Pins: func(*Checkout) ([]string, error) {
			var pins []string
			for _, path := range slices.Sorted(maps.Keys(files)) {
				pins = append(pins, path+"\n"+files[path])
			}
			return pins, nil
		},
		Files: func(*Checkout) ([]string, error) { return []string{fetched}, nil },
		Assemble: func(_ context.Context, _ *Checkout, root string) error {
			if assemblies != nil {
				*assemblies++
			}
			for path, content := range files {
				target := filepath.Join(root, path)
				if err := os.MkdirAll(filepath.Dir(target), 0700); err != nil {
					return err
				}
				if err := os.WriteFile(target, []byte(content), 0700); err != nil {
					return err
				}
			}
			return nil
		},
	}
}

// declaring returns a checkout of origin whose lock declares what origin
// assembles to.
func declaring(t *testing.T, origin Origin) *Checkout {
	t.Helper()
	checkout := &Checkout{Workspace: t.TempDir(), origins: []Origin{origin}}
	pins, err := checkout.pins(origin)
	if err != nil {
		t.Fatal(err)
	}
	digest, err := checkout.build(context.Background(), origin, filepath.Join(t.TempDir(), "tree"))
	if err != nil {
		t.Fatal(err)
	}
	checkout.Lock.Assembled = map[string]Assembled{origin.Name: {Pins: pins, Digest: digest}}
	return checkout
}

func isolateAccount(t *testing.T) {
	t.Helper()
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CACHE_HOME", filepath.Join(home, ".cache"))
}

func TestACheckoutDeclaresATreeOnlyForThePinsItHolds(t *testing.T) {
	checkout := declaring(t, planted("environment.tools", map[string]string{"usr/bin/tool": "first"}, nil))
	declared, err := checkout.Digest("environment.tools")
	if err != nil || declared != checkout.Lock.Assembled["environment.tools"].Digest || !strings.HasPrefix(declared, "sha256:") {
		t.Fatalf("the checkout declares %q: %v", declared, err)
	}
	// The same lock, in a checkout that pins the tree to something else,
	// names the tree the old pins made: it declares nothing.
	edited := &Checkout{Workspace: checkout.Workspace, Lock: checkout.Lock, origins: []Origin{
		planted("environment.tools", map[string]string{"usr/bin/tool": "second"}, nil),
	}}
	_, err = edited.Digest("environment.tools")
	if err == nil || !strings.Contains(err.Error(), "environment.tools") || !strings.Contains(err.Error(), "collider environment pin") {
		t.Fatalf("a lock written for other pins: %v", err)
	}
	if _, err := checkout.Digest("environment.other"); err == nil {
		t.Fatal("declared a tree the environment does not have")
	}
}

func TestProvisionKeepsOnlyTheBytesTheLockDeclares(t *testing.T) {
	isolateAccount(t)
	var assemblies int
	origin := planted("environment.tools", map[string]string{"usr/bin/tool": "#!/bin/sh\n", "usr/share/notes": "notes"}, &assemblies)
	checkout := declaring(t, origin)
	assemblies = 0
	ctx := context.Background()
	var ended []error
	assembling := func() func(error) { return func(err error) { ended = append(ended, err) } }

	fetch(t)
	lease, err := checkout.Provision(ctx, "environment.tools", assembling)
	if err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(filepath.Join(lease.Path, "usr/bin/tool")); err != nil || string(data) != "#!/bin/sh\n" {
		t.Fatalf("the tree's tool holds %q: %v", data, err)
	}
	// The account keeps the tree alone, without what it was assembled from.
	if fileKept(t) {
		t.Fatal("the account kept the file the tree was assembled from beside the tree")
	}
	// The account keeps the tree sealed: as its archive would extract.
	if info, err := os.Stat(filepath.Join(lease.Path, "usr/bin")); err != nil || info.Mode().Perm() != 0755 {
		t.Fatalf("the tree's directory is kept as %v: %v", info.Mode(), err)
	}
	lease.Release()
	again, err := checkout.Provision(ctx, "environment.tools", assembling)
	if err != nil || again.Path != lease.Path {
		t.Fatalf("the tree was provisioned again at %s, first at %s: %v", again.Path, lease.Path, err)
	}
	again.Release()
	if assemblies != 1 || len(ended) != 1 || ended[0] != nil {
		t.Fatalf("two provisions assembled %d times and reported %v", assemblies, ended)
	}

	// A lock that declares other bytes for the same pins is refused, and
	// the account keeps nothing under the digest it declares.
	absent := strings.Repeat("0", 64)
	other := &Checkout{Workspace: checkout.Workspace, origins: checkout.origins, Lock: Lock{Assembled: map[string]Assembled{
		"environment.tools": {Pins: checkout.Lock.Assembled["environment.tools"].Pins, Digest: "sha256:" + absent},
	}}}
	fetch(t)
	_, err = other.Provision(ctx, "environment.tools", assembling)
	if err == nil || !strings.Contains(err.Error(), "environment.tools assembles to "+checkout.Lock.Assembled["environment.tools"].Digest) {
		t.Fatalf("an assembly the lock does not declare: %v", err)
	}
	// What a refused assembly read is still there for whoever looks into it.
	if !fileKept(t) {
		t.Fatal("a refused assembly took the file it read with it")
	}
	store, err := cache.Open(Section)
	if err != nil {
		t.Fatal(err)
	}
	if kept, found, err := store.Find(ctx, absent, func(string) bool { return true }); err != nil || found {
		kept.Release()
		t.Fatalf("the account kept the refused tree: %v", err)
	}
	if len(ended) != 2 || ended[1] == nil {
		t.Fatalf("the refused assembly was reported as %v", ended)
	}
}

func TestVerifyKeepsTheFetchedFilesAndNoTree(t *testing.T) {
	isolateAccount(t)
	checkout := declaring(t, planted("environment.tools", map[string]string{"usr/bin/tool": "#!/bin/sh\n"}, nil))
	ctx := context.Background()
	scratch := filepath.Join(t.TempDir(), "scratch")
	fetch(t)
	if err := checkout.Verify(ctx, "environment.tools", scratch); err != nil {
		t.Fatal(err)
	}
	if !fileKept(t) {
		t.Fatal("verifying the tree discarded the file it is assembled from")
	}
	if left, err := os.ReadDir(scratch); err != nil || len(left) != 0 {
		t.Fatalf("the verification left %v behind: %v", left, err)
	}
	store, err := cache.Open(Section)
	if err != nil {
		t.Fatal(err)
	}
	digest := strings.TrimPrefix(checkout.Lock.Assembled["environment.tools"].Digest, "sha256:")
	if kept, found, err := store.Find(ctx, digest, func(string) bool { return true }); err != nil || found {
		kept.Release()
		t.Fatalf("the account kept the verified tree: %v", err)
	}

	// A lock that declares other bytes for the same pins fails, and so does
	// a tree the environment does not have.
	other := &Checkout{Workspace: checkout.Workspace, origins: checkout.origins, Lock: Lock{Assembled: map[string]Assembled{
		"environment.tools": {Pins: checkout.Lock.Assembled["environment.tools"].Pins, Digest: "sha256:" + strings.Repeat("0", 64)},
	}}}
	err = other.Verify(ctx, "environment.tools", scratch)
	if err == nil || !strings.Contains(err.Error(), "environment.tools assembles to "+checkout.Lock.Assembled["environment.tools"].Digest) {
		t.Fatalf("an assembly the lock does not declare: %v", err)
	}
	if err := checkout.Verify(ctx, "environment.other", scratch); err == nil {
		t.Fatal("verified a tree the environment does not have")
	}
}

func TestVerifyDiscardsACopyThatNoLongerHoldsItsBytes(t *testing.T) {
	isolateAccount(t)
	var assemblies int
	checkout := declaring(t, planted("environment.tools", map[string]string{"usr/bin/tool": "#!/bin/sh\n"}, &assemblies))
	ctx := context.Background()
	scratch := filepath.Join(t.TempDir(), "scratch")
	lease, err := checkout.Provision(ctx, "environment.tools", nil)
	if err != nil {
		t.Fatal(err)
	}
	lease.Release()
	// The copy the account holds is read as it is and left alone.
	if err := checkout.Verify(ctx, "environment.tools", scratch); err != nil {
		t.Fatal(err)
	}
	again, err := checkout.Provision(ctx, "environment.tools", nil)
	if err != nil || again.Path != lease.Path {
		t.Fatalf("a verified copy was replaced, now at %s: %v", again.Path, err)
	}
	again.Release()

	tool := filepath.Join(lease.Path, "usr/bin/tool")
	if err := errors.Join(os.Chmod(tool, 0755), os.WriteFile(tool, []byte("#!/bin/sh\nexit 1\n"), 0755)); err != nil {
		t.Fatal(err)
	}
	err = checkout.Verify(ctx, "environment.tools", scratch)
	if err == nil || !strings.Contains(err.Error(), "the account's copy of environment.tools holds") || !strings.Contains(err.Error(), "discarded") {
		t.Fatalf("a copy whose tool was rewritten: %v", err)
	}
	if _, err := os.Stat(lease.Path); !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("the account still holds the rewritten copy: %v", err)
	}
	// The next reader assembles the declared bytes again.
	assemblies = 0
	restored, err := checkout.Provision(ctx, "environment.tools", nil)
	if err != nil {
		t.Fatal(err)
	}
	defer restored.Release()
	if data, err := os.ReadFile(filepath.Join(restored.Path, "usr/bin/tool")); err != nil || string(data) != "#!/bin/sh\n" || assemblies != 1 {
		t.Fatalf("the restored tool holds %q after %d assemblies: %v", data, assemblies, err)
	}
}

func TestRelockDeclaresWhatEveryTreeAssemblesTo(t *testing.T) {
	isolateAccount(t)
	key := newSigner(t)
	list := gzipped(t, release)
	fixture := served{t: t,
		signed: map[string][]byte{"https://archive.example.invalid/dated/dists/stable/InRelease": key.sign(t, suiteIndex(list))},
		files:  map[string][]byte{"https://archive.example.invalid/dated/dists/stable/main/binary-amd64/Packages.gz": list},
	}
	workspace := t.TempDir()
	writeFixture(t, filepath.Join(workspace, DeclarationFile),
		`{"archive":"https://archive.example.invalid/dated","suites":["stable"],"components":["main"],"architecture":"amd64","trees":{"tools":{"packages":["app"]}}}`)
	writeFixture(t, filepath.Join(workspace, KeyringFile), string(key.keyring))
	origin := planted("environment.planted", map[string]string{"opt/tool": "tool"}, nil)
	scratch := filepath.Join(t.TempDir(), "scratch")
	told := map[string]string{}
	ctx := context.Background()
	lock, err := relock(ctx, workspace, scratch, fixture, []Origin{origin}, func(tree, digest string) { told[tree] = digest })
	if err != nil {
		t.Fatal(err)
	}
	declared := lock.Assembled["environment.planted"]
	if len(lock.Trees["tools"]) != 6 || !strings.HasPrefix(declared.Digest, "sha256:") || declared.Pins == "" || told["environment.planted"] != declared.Digest {
		t.Fatalf("the lock pins %d packages and declares %+v, told as %v", len(lock.Trees["tools"]), declared, told)
	}
	if left, err := os.ReadDir(scratch); err != nil || len(left) != 0 {
		t.Fatalf("the assemblies left %v behind: %v", left, err)
	}

	// The written lock reads back, and a host assembles the tree to the
	// digest it declares.
	if err := lock.Write(workspace); err != nil {
		t.Fatal(err)
	}
	_, read, err := Load(workspace)
	if err != nil {
		t.Fatal(err)
	}
	checkout := &Checkout{Workspace: workspace, Lock: read, origins: []Origin{origin}}
	lease, err := checkout.Provision(ctx, "environment.planted", nil)
	if err != nil {
		t.Fatal(err)
	}
	defer lease.Release()
	if filepath.Base(lease.Path) != strings.TrimPrefix(declared.Digest, "sha256:") {
		t.Fatalf("the tree is kept at %s, and declared as %s", lease.Path, declared.Digest)
	}
}
