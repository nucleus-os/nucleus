package bitmeadowbuild

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidapp"
)

func TestManifestAndLockMustAgree(t *testing.T) {
	const exact = `{"exact":["0.0.0-candidate"]}`
	const interval = `{"range":[{"lowerBound":"0.0.1","upperBound":"0.1.0"}]}`
	for _, c := range []struct {
		req, selected string
		ok            bool
	}{
		{exact, "0.0.0-candidate", true}, {exact, "0.0.1", false},
		{interval, "0.0.1", true}, {interval, "0.0.12", true}, {interval, "0.1.0", false}, {interval, "0.0.0", false},
	} {
		data := fmt.Appendf(nil, `{"dependencies":[{"sourceControl":[{"identity":"bitmeadow-sdk","location":{"remote":[{"urlString":"%s"}]},"requirement":%s}]}],"targets":[{"name":"Example","type":"executable","dependencies":[{"product":["Bitmeadow","bitmeadow-sdk",null,null]}]}]}`, source, c.req)
		if err := validateTarget(data, "Example", c.selected); (err == nil) != c.ok {
			t.Errorf("%s at %s: %v", c.req, c.selected, err)
		}
	}
}

func TestResolveExactPin(t *testing.T) {
	project, store := t.TempDir(), t.TempDir()
	write := func(path string, data []byte) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, data, 0644); err != nil {
			t.Fatal(err)
		}
	}
	encode := func(value any) []byte {
		b, err := json.Marshal(value)
		if err != nil {
			t.Fatal(err)
		}
		return b
	}
	rev := strings.Repeat("c", 40)
	lock := filepath.Join(project, "Package.resolved")
	selectPin := func(v string) []byte {
		data := []byte(fmt.Sprintf(`{"pins":[{"identity":"bitmeadow-sdk","kind":"remoteSourceControl","location":"%s.git","state":{"version":"%s","revision":"%s"}}],"version":3}`, source, v, rev))
		write(lock, data)
		return data
	}
	dir := filepath.Join(store, "1.2.3")
	native := filepath.Join(dir, "arm64-v8a")
	for _, file := range append([]string{"libBitmeadow.a", "Modules/Bitmeadow.swiftinterface", "JNI.ld", "JNI.exports", "libSwiftJava.so"}, requiredSupport...) {
		write(filepath.Join(native, file), []byte(file))
	}
	aar := filepath.Join(dir, "bitmeadow.aar")
	write(aar, []byte("release"))
	sums, err := androidapp.Artifacts(native, aar)
	if err != nil {
		t.Fatal(err)
	}
	manifest := encode(androidapp.Manifest{Requirements: androidapp.Requirements{ABI: "arm64-v8a", Target: "aarch64-unknown-linux-android33", MinSDK: "33", Swift: "swift-6.4.4-RELEASE"}, SHA256: sums})
	path := filepath.Join(dir, "android-sdk.json")
	write(path, manifest)
	write(filepath.Join(store, "2.0.0", receipt), encode(androidapp.Installation{}))
	install := func(revision string) {
		write(filepath.Join(dir, receipt), encode(androidapp.Installation{Revision: revision, ManifestSHA256: fmt.Sprintf("%x", sha256.Sum256(manifest))}))
	}
	reject := func(want string) {
		t.Helper()
		if _, err := Resolve(project, store); err == nil || !strings.Contains(err.Error(), want) {
			t.Fatalf("wanted %q, got %v", want, err)
		}
	}
	install(rev)
	raw := selectPin("1.2.1")
	reject("installed versions: [1.2.3 2.0.0]")
	if got, err := os.ReadFile(lock); err != nil || !bytes.Equal(got, raw) {
		t.Fatal("resolver edited the package lock")
	}
	selectPin("../../escape")
	reject("exact version")
	selectPin("1.2.3")
	sdk, err := Resolve(project, store)
	if err != nil || sdk.Native != native || sdk.Revision != rev {
		t.Fatalf("%+v %v", sdk, err)
	}
	install(strings.Repeat("d", 40))
	reject("revision mismatch")
	install(rev)
	write(path, []byte("{}"))
	reject("manifest checksum mismatch")
	write(path, manifest)
	write(filepath.Join(native, "gradle/settings.gradle.kts"), []byte("damaged"))
	reject("checksum mismatch")
}

func TestSelectionRequiresUniqueOfficialSource(t *testing.T) {
	dir := t.TempDir()
	for _, pair := range []struct{ pins, want string }{
		{"", "no bitmeadow-sdk"},
		{`{"identity":"bitmeadow-sdk","location":"https://elsewhere/bitmeadow-sdk"}`, "unexpected bitmeadow-sdk source"},
		{strings.Repeat(`{"identity":"bitmeadow-sdk","kind":"remoteSourceControl","location":"https://github.com/bitmeadowhq/bitmeadow-sdk","state":{"version":"1.0.0","revision":"1234567890123456789012345678901234567890"}},`, 2) + `{}`, "duplicate"},
	} {
		if err := os.WriteFile(filepath.Join(dir, "Package.resolved"), []byte(`{"pins":[`+pair.pins+`]}`), 0644); err != nil {
			t.Fatal(err)
		}
		if _, err := Selection(dir); err == nil || !strings.Contains(err.Error(), pair.want) {
			t.Fatalf("expected %q, got %v", pair.want, err)
		}
	}
}
