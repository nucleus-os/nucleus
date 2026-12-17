package environment

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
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

// archive serves a fixture archive from memory.
type archive struct {
	t      *testing.T
	signed map[string][]byte
	files  map[string][]byte
}

func (a archive) Signed(_ context.Context, url string) ([]byte, error) {
	data, ok := a.signed[url]
	if !ok {
		return nil, fmt.Errorf("no %s", url)
	}
	return data, nil
}

func (a archive) Pinned(_ context.Context, url, sum string) (string, func(), error) {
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
	served := archive{t: t,
		signed: map[string][]byte{"https://archive.example.invalid/dated/dists/stable/InRelease": signed},
		files:  map[string][]byte{"https://archive.example.invalid/dated/dists/stable/main/binary-amd64/Packages.gz": packages},
	}
	lock, err := declaration.Resolve(context.Background(), key.keyring, served)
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
	if err := os.WriteFile(filepath.Join(workspace, DeclarationFile),
		[]byte(`{"archive":"a","suites":["stable"],"components":["main"],"architecture":"amd64","trees":{"tools":{"packages":["app"]}}}`), 0644); err != nil {
		t.Fatal(err)
	}
	_, read, err := Load(workspace)
	if err != nil {
		t.Fatal(err)
	}
	if len(read.Trees["tools"]) != 6 || read.Trees["tools"][0] != lock.Trees["tools"][0] {
		t.Fatalf("the lock reads back as %+v", read.Trees)
	}
	if err := os.WriteFile(filepath.Join(workspace, DeclarationFile),
		[]byte(`{"archive":"a","suites":["stable"],"components":["main"],"architecture":"amd64","trees":{"tools":{"packages":["app"]},"more":{"packages":["shell"]}}}`), 0644); err != nil {
		t.Fatal(err)
	}
	if _, _, err := Load(workspace); err == nil || !strings.Contains(err.Error(), "more") {
		t.Fatalf("a declared tree the lock does not pin must be named, got %v", err)
	}
}

func TestResolveRefusesAnIndexTheKeyringDidNotSign(t *testing.T) {
	key, stranger := newSigner(t), newSigner(t)
	packages := gzipped(t, release)
	url := "https://archive.example.invalid/dated/dists/stable/"
	serve := func(signed, list []byte) archive {
		return archive{t: t, signed: map[string][]byte{url + "InRelease": signed}, files: map[string][]byte{url + "main/binary-amd64/Packages.gz": list}}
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

func TestTreeDigestFollowsItsPackagesAndDeclaration(t *testing.T) {
	pins := []Pin{{Name: "app", SHA256: "aa"}, {Name: "shell", SHA256: "bb"}}
	tree := Tree{Links: map[string]string{"usr/bin/awk": "mawk"}}
	digest := tree.Digest(pins)
	if digest != tree.Digest(pins) {
		t.Fatal("a tree's digest must follow its inputs alone")
	}
	if digest == tree.Digest([]Pin{{Name: "app", SHA256: "aa"}, {Name: "shell", SHA256: "cc"}}) {
		t.Fatal("a changed package must change the digest")
	}
	if digest == (Tree{Links: map[string]string{"usr/bin/awk": "gawk"}}).Digest(pins) {
		t.Fatal("a changed link must change the digest")
	}
	if digest == (Tree{Links: tree.Links, Files: map[string]string{"etc/hosts": ""}}).Digest(pins) {
		t.Fatal("an added file must change the digest")
	}
}
