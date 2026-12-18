package environment

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ProtonMail/go-crypto/openpgp"
	"github.com/ProtonMail/go-crypto/openpgp/armor"
	"github.com/ProtonMail/go-crypto/openpgp/clearsign"
	"github.com/ProtonMail/go-crypto/openpgp/packet"
)

// signer is an archive signing key and its armored public keyring.
type signer struct {
	entity  *openpgp.Entity
	keyring []byte
}

func newSigner(t *testing.T) signer {
	t.Helper()
	entity, err := openpgp.NewEntity("Archive", "", "archive@example.invalid", &packet.Config{Algorithm: packet.PubKeyAlgoEdDSA})
	if err != nil {
		t.Fatal(err)
	}
	var keyring bytes.Buffer
	armored, err := armor.Encode(&keyring, openpgp.PublicKeyType, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := entity.Serialize(armored); err != nil {
		t.Fatal(err)
	}
	armored.Close()
	return signer{entity: entity, keyring: keyring.Bytes()}
}

func (s signer) sign(t *testing.T, text string) []byte {
	t.Helper()
	var signed bytes.Buffer
	plaintext, err := clearsign.Encode(&signed, s.entity.PrivateKey, nil)
	if err != nil {
		t.Fatal(err)
	}
	plaintext.Write([]byte(text))
	if err := plaintext.Close(); err != nil {
		t.Fatal(err)
	}
	return signed.Bytes()
}

// served serves a fixture archive from memory.
type served struct {
	t      *testing.T
	signed map[string][]byte
	files  map[string][]byte
}

func (a served) Signed(_ context.Context, url string) ([]byte, error) {
	data, ok := a.signed[url]
	if !ok {
		return nil, fmt.Errorf("no %s", url)
	}
	return data, nil
}

func (a served) Pinned(_ context.Context, url, sum string) (string, func(), error) {
	data, ok := a.files[url]
	if !ok {
		return "", nil, fmt.Errorf("no %s", url)
	}
	if digest := sha256.Sum256(data); hex.EncodeToString(digest[:]) != sum {
		return "", nil, fmt.Errorf("%s does not match sha256:%s", url, sum)
	}
	path := filepath.Join(a.t.TempDir(), "file")
	if err := os.WriteFile(path, data, 0644); err != nil {
		return "", nil, err
	}
	return path, func() {}, nil
}

func gzipped(t *testing.T, text string) []byte {
	t.Helper()
	var data bytes.Buffer
	writer := gzip.NewWriter(&data)
	writer.Write([]byte(text))
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	return data.Bytes()
}

// suiteIndex is a suite's index recording the package list's digest.
func suiteIndex(packages []byte) string {
	digest := sha256.Sum256(packages)
	return "Origin: Fixture\nSuite: stable\nMD5Sum:\n 00000000000000000000000000000000 1 main/binary-amd64/Packages.gz\nSHA256:\n " +
		hex.EncodeToString(digest[:]) + " " + fmt.Sprint(len(packages)) + " main/binary-amd64/Packages.gz\n"
}

var declaration = Declaration{
	Archive: "https://archive.example.invalid/dated", Suites: []string{"stable"}, Components: []string{"main"}, Architecture: "amd64",
	Trees: map[string]Tree{"tools": {Packages: []string{"app"}}},
}

func TestResolvePinsPackagesUnderTheArchiveSignature(t *testing.T) {
	key := newSigner(t)
	packages := gzipped(t, release)
	signed := key.sign(t, suiteIndex(packages))
	fixture := served{t: t,
		signed: map[string][]byte{"https://archive.example.invalid/dated/dists/stable/InRelease": signed},
		files:  map[string][]byte{"https://archive.example.invalid/dated/dists/stable/main/binary-amd64/Packages.gz": packages},
	}
	lock, err := declaration.Resolve(context.Background(), key.keyring, fixture)
	if err != nil {
		t.Fatal(err)
	}
	var pinned []string
	for _, pin := range lock.Trees["tools"] {
		pinned = append(pinned, pin.Name)
	}
	if got := strings.Join(pinned, " "); got != "app libbase libextra loader postman shell" {
		t.Fatalf("the lock pins %s", got)
	}
	if digest := sha256.Sum256(signed); lock.Indices["stable"] != hex.EncodeToString(digest[:]) {
		t.Fatalf("the lock records index %s", lock.Indices["stable"])
	}

	workspace := t.TempDir()
	if err := os.MkdirAll(filepath.Join(workspace, "collider", "toolchain"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := lock.Write(workspace); err != nil {
		t.Fatal(err)
	}
	// declare writes what the checkout declares, as an edit to the lock's
	// declaration.
	declare := func(edit func(*Declaration)) {
		t.Helper()
		edited := declaration
		edited.Trees = map[string]Tree{"tools": declaration.Trees["tools"]}
		edit(&edited)
		data, err := json.Marshal(edited)
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(workspace, DeclarationFile), data, 0644); err != nil {
			t.Fatal(err)
		}
	}
	declare(func(*Declaration) {})
	_, read, err := Load(workspace)
	if err != nil {
		t.Fatal(err)
	}
	if len(read.Trees["tools"]) != 6 || read.Trees["tools"][0] != lock.Trees["tools"][0] {
		t.Fatalf("the lock reads back as %+v", read.Trees)
	}
	// Where the archive is served today and what a tree generates choose
	// no package, so the lock still answers the declaration.
	declare(func(edited *Declaration) {
		edited.Current = "https://archive.example.invalid/today"
		edited.Trees["tools"] = Tree{Packages: []string{"app"}, Links: map[string]string{"usr/bin/awk": "mawk"}}
	})
	if _, _, err := Load(workspace); err != nil {
		t.Fatalf("a declaration that asks the archive for the same packages: %v", err)
	}
	// Anything resolution reads leaves the lock pinning another request.
	for name, edit := range map[string]func(*Declaration){
		"another snapshot":  func(edited *Declaration) { edited.Archive = "https://archive.example.invalid/later" },
		"another suite":     func(edited *Declaration) { edited.Suites = []string{"stable", "stable-updates"} },
		"another component": func(edited *Declaration) { edited.Components = []string{"main", "universe"} },
		"another variant":   func(edited *Declaration) { edited.Variant = "amd64v3" },
		"another package":   func(edited *Declaration) { edited.Trees["tools"] = Tree{Packages: []string{"app", "shell"}} },
		"a tree beneath it": func(edited *Declaration) {
			edited.Trees["tools"] = Tree{Packages: []string{"app"}, Over: []string{"runtime"}}
		},
		"another tree": func(edited *Declaration) { edited.Trees["more"] = Tree{Packages: []string{"shell"}} },
	} {
		declare(edit)
		if _, _, err := Load(workspace); err == nil || !strings.Contains(err.Error(), "collider environment pin") {
			t.Fatalf("%s: a lock resolved from another declaration must be refused, got %v", name, err)
		}
	}
}

// TestResolvePinsTheVariantsPackages serves an archive whose variant builds
// one package of the architecture, and requires a declaration that names the
// variant to pin the file the variant's list names, and one that names none
// to pin the architecture's own.
func TestResolvePinsTheVariantsPackages(t *testing.T) {
	key := newSigner(t)
	baseline := gzipped(t, release)
	variant := gzipped(t, strings.ReplaceAll(release, "app_1.0-1_amd64.deb", "app_1.0-1_amd64v3.deb"))
	entry := func(name string, list []byte) string {
		digest := sha256.Sum256(list)
		return " " + hex.EncodeToString(digest[:]) + " " + fmt.Sprint(len(list)) + " " + name + "\n"
	}
	index := "Origin: Fixture\nSuite: stable\nSHA256:\n" +
		entry("main/binary-amd64/Packages.gz", baseline) + entry("main/binary-amd64v3/Packages.gz", variant)
	url := "https://archive.example.invalid/dated/dists/stable/"
	fixture := served{t: t,
		signed: map[string][]byte{url + "InRelease": key.sign(t, index)},
		files:  map[string][]byte{url + "main/binary-amd64/Packages.gz": baseline, url + "main/binary-amd64v3/Packages.gz": variant},
	}
	pinned := func(declared Declaration) string {
		t.Helper()
		lock, err := declared.Resolve(context.Background(), key.keyring, fixture)
		if err != nil {
			t.Fatal(err)
		}
		for _, pin := range lock.Trees["tools"] {
			if pin.Name == "app" {
				return pin.Path
			}
		}
		t.Fatalf("the lock pins no app: %+v", lock.Trees["tools"])
		return ""
	}
	if got := pinned(declaration); got != "pool/main/a/app/app_1.0-1_amd64.deb" {
		t.Fatalf("a declaration that names no variant pins %s", got)
	}
	declared := declaration
	declared.Variant = "amd64v3"
	if got := pinned(declared); got != "pool/main/a/app/app_1.0-1_amd64v3.deb" {
		t.Fatalf("a declaration that names the variant pins %s", got)
	}
}

func TestResolveRefusesAnIndexTheKeyringDidNotSign(t *testing.T) {
	key, stranger := newSigner(t), newSigner(t)
	packages := gzipped(t, release)
	url := "https://archive.example.invalid/dated/dists/stable/"
	serve := func(signed, list []byte) served {
		return served{t: t, signed: map[string][]byte{url + "InRelease": signed}, files: map[string][]byte{url + "main/binary-amd64/Packages.gz": list}}
	}

	if _, err := declaration.Resolve(context.Background(), key.keyring, serve(stranger.sign(t, suiteIndex(packages)), packages)); err == nil {
		t.Fatal("an index another key signed must be refused")
	}

	altered := bytes.Replace(key.sign(t, suiteIndex(packages)), []byte("Suite: stable"), []byte("Suite: staple"), 1)
	if _, err := declaration.Resolve(context.Background(), key.keyring, serve(altered, packages)); err == nil {
		t.Fatal("an index changed after signing must be refused")
	}

	if _, err := declaration.Resolve(context.Background(), key.keyring, serve([]byte(suiteIndex(packages)), packages)); err == nil {
		t.Fatal("an unsigned index must be refused")
	}

	other := gzipped(t, release+updates)
	if _, err := declaration.Resolve(context.Background(), key.keyring, serve(key.sign(t, suiteIndex(packages)), other)); err == nil {
		t.Fatal("a package list the signed index does not record must be refused")
	}
}

func TestATreeOfPackagesIsPinnedToItsPackagesAndDeclaration(t *testing.T) {
	origin := packages("environment.tools", "tools")
	pinned := func(tree Tree, pins ...Pin) string {
		t.Helper()
		checkout := &Checkout{Declaration: Declaration{Trees: map[string]Tree{"tools": tree}}, Lock: Lock{Trees: map[string][]Pin{"tools": pins}}}
		digest, err := checkout.pins(origin)
		if err != nil {
			t.Fatal(err)
		}
		return digest
	}
	app, shell := Pin{Name: "app", SHA256: "aa"}, Pin{Name: "shell", SHA256: "bb"}
	tree := Tree{Links: map[string]string{"usr/bin/awk": "mawk"}}
	digest := pinned(tree, app, shell)
	if digest != pinned(tree, app, shell) {
		t.Fatal("a tree's pins must follow its inputs alone")
	}
	// The trees beneath it and the packages it names only chose the pins.
	if digest != pinned(Tree{Links: tree.Links, Over: []string{"runtime"}, Packages: []string{"app"}}, app, shell) {
		t.Fatal("what chose the packages must not change the pins")
	}
	if digest == pinned(tree, app, Pin{Name: "shell", SHA256: "cc"}) {
		t.Fatal("a changed package must change the pins")
	}
	if digest == pinned(Tree{Links: map[string]string{"usr/bin/awk": "gawk"}}, app, shell) {
		t.Fatal("a changed link must change the pins")
	}
	if digest == pinned(Tree{Links: tree.Links, Files: map[string]string{"etc/hosts": ""}}, app, shell) {
		t.Fatal("an added file must change the pins")
	}
}

func TestFetchAsksTheArchiveAsItIsTodayBeforeTheDatedOne(t *testing.T) {
	kept, replaced := []byte("a package today's archive still holds"), []byte("a package a newer version replaced")
	pin := func(name string, data []byte) Pin {
		digest := sha256.Sum256(data)
		return Pin{Name: name, Path: "pool/main/" + name + ".deb", SHA256: hex.EncodeToString(digest[:])}
	}
	fixture := served{t: t, files: map[string][]byte{
		"https://archive.example.invalid/current/pool/main/kept.deb": kept,
		// Today's archive holds other bytes at the replaced package's path.
		"https://archive.example.invalid/current/pool/main/replaced.deb": []byte("the newer version"),
		"https://archive.example.invalid/dated/pool/main/replaced.deb":   replaced,
	}}
	both := Declaration{Archive: "https://archive.example.invalid/dated", Current: "https://archive.example.invalid/current"}
	archives, release, err := both.Fetch(context.Background(), fixture, []Pin{pin("kept", kept), pin("replaced", replaced)})
	if err != nil {
		t.Fatal(err)
	}
	defer release()
	for name, want := range map[string][]byte{"kept": kept, "replaced": replaced} {
		if data, err := os.ReadFile(archives[name]); err != nil || !bytes.Equal(data, want) {
			t.Fatalf("%s was fetched as %q: %v", name, data, err)
		}
	}
	// A package neither holds fails, naming it.
	if _, _, err := both.Fetch(context.Background(), fixture, []Pin{pin("absent", []byte("absent"))}); err == nil || !strings.Contains(err.Error(), "package absent") {
		t.Fatalf("a package no archive holds: %v", err)
	}
}
