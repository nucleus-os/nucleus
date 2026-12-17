package environment

import (
	"strings"
	"testing"
)

func TestVersionsOrderAsDpkgOrdersThem(t *testing.T) {
	ascending := [][2]string{
		{"1.0", "1.1"},
		{"1.9", "1.10"},
		{"2.43-2ubuntu2", "2.43-2ubuntu2.8"},
		{"1.0~rc1", "1.0"},
		{"1.0~rc1", "1.0~rc2"},
		{"1.0", "1.0+dfsg"},
		{"1.0-1", "1:0.1-1"},
		{"1:21.1.8-6ubuntu1", "1:21.1.8-6ubuntu1.1"},
		{"1.3.dfsg+really1.3.1-1ubuntu3", "1.3.dfsg+really1.3.2-1"},
		{"1.0", "1.0-1"},
		{"1.0a", "1.0+"},
		{"7.0", "07.1"},
	}
	for _, pair := range ascending {
		if compareVersions(pair[0], pair[1]) >= 0 || compareVersions(pair[1], pair[0]) <= 0 {
			t.Errorf("%s must order before %s", pair[0], pair[1])
		}
	}
	for _, pair := range [][2]string{{"1.0", "1.0"}, {"0:1.0", "1.0"}, {"1.00", "1.0"}, {"1.0-0", "1.0"}} {
		if compareVersions(pair[0], pair[1]) != 0 {
			t.Errorf("%s must equal %s", pair[0], pair[1])
		}
	}
}

const release = `Package: app
Version: 1.0-1
Architecture: amd64
Depends: libbase (>= 2.0), shell | fancy-shell, mail-agent,
 libextra:any
Pre-Depends: loader
Filename: pool/main/a/app/app_1.0-1_amd64.deb
Size: 10
SHA256: 0000000000000000000000000000000000000000000000000000000000000001

Package: libbase
Version: 2.0-1
Architecture: amd64
Filename: pool/main/l/libbase/libbase_2.0-1_amd64.deb
Size: 20
SHA256: 0000000000000000000000000000000000000000000000000000000000000002

Package: shell
Version: 5.0
Architecture: amd64
Filename: pool/main/s/shell/shell_5.0_amd64.deb
Size: 30
SHA256: 0000000000000000000000000000000000000000000000000000000000000003

Package: fancy-shell
Version: 9.0
Architecture: amd64
Filename: pool/main/f/fancy-shell/fancy-shell_9.0_amd64.deb
Size: 40
SHA256: 0000000000000000000000000000000000000000000000000000000000000004

Package: postman
Version: 1.0
Architecture: all
Provides: mail-agent
Filename: pool/main/p/postman/postman_1.0_all.deb
Size: 50
SHA256: 0000000000000000000000000000000000000000000000000000000000000005

Package: libextra
Version: 3.0
Architecture: amd64
Filename: pool/main/l/libextra/libextra_3.0_amd64.deb
Size: 60
SHA256: 0000000000000000000000000000000000000000000000000000000000000006

Package: loader
Version: 1.0
Architecture: amd64
Filename: pool/main/l/loader/loader_1.0_amd64.deb
Size: 70
SHA256: 0000000000000000000000000000000000000000000000000000000000000007

Package: foreign
Version: 1.0
Architecture: arm64
Filename: pool/main/f/foreign/foreign_1.0_arm64.deb
Size: 80
SHA256: 0000000000000000000000000000000000000000000000000000000000000008
`

const updates = `Package: libbase
Version: 2.0-1ubuntu0.1
Architecture: amd64
Filename: pool/main/l/libbase/libbase_2.0-1ubuntu0.1_amd64.deb
Size: 21
SHA256: 0000000000000000000000000000000000000000000000000000000000000009

Package: shell
Version: 4.0
Architecture: amd64
Filename: pool/main/s/shell/shell_4.0_amd64.deb
Size: 31
SHA256: 000000000000000000000000000000000000000000000000000000000000000a
`

func index(t *testing.T, files ...string) *Index {
	t.Helper()
	index := NewIndex("amd64")
	for _, file := range files {
		if err := index.Read(strings.NewReader(file)); err != nil {
			t.Fatal(err)
		}
	}
	return index
}

func names(packages []Package) string {
	var names []string
	for _, entry := range packages {
		names = append(names, entry.Name+"="+entry.Version)
	}
	return strings.Join(names, " ")
}

func TestClosureTakesTheLatestVersionAndTheFirstAlternative(t *testing.T) {
	closure, err := index(t, release, updates).Closure([]string{"app"})
	if err != nil {
		t.Fatal(err)
	}
	// The update replaces libbase, the older shell in updates does not
	// replace the release's, the first alternative wins over fancy-shell,
	// the only provider satisfies mail-agent, and another architecture's
	// package is never read.
	want := "app=1.0-1 libbase=2.0-1ubuntu0.1 libextra=3.0 loader=1.0 postman=1.0 shell=5.0"
	if got := names(closure); got != want {
		t.Fatalf("closure is\n%s\nwant\n%s", got, want)
	}
}

func TestClosureKeepsAnAlternativeTheCallerNamed(t *testing.T) {
	closure, err := index(t, release).Closure([]string{"app", "fancy-shell"})
	if err != nil {
		t.Fatal(err)
	}
	if got := names(closure); strings.Contains(got, " shell=") || !strings.Contains(got, "fancy-shell=9.0") {
		t.Fatalf("closure %s must satisfy the shell with the named alternative alone", got)
	}
}

func TestClosureRefusesToChooseBetweenProviders(t *testing.T) {
	second := `Package: courier
Version: 1.0
Architecture: amd64
Provides: mail-agent (= 2.0)
Filename: pool/main/c/courier/courier_1.0_amd64.deb
Size: 90
SHA256: 000000000000000000000000000000000000000000000000000000000000000b
`
	_, err := index(t, release, second).Closure([]string{"app"})
	if err == nil || !strings.Contains(err.Error(), "courier, postman") {
		t.Fatalf("closure must name both providers of mail-agent, got %v", err)
	}
	closure, err := index(t, release, second).Closure([]string{"app", "courier"})
	if err != nil {
		t.Fatal(err)
	}
	if got := names(closure); strings.Contains(got, "postman") {
		t.Fatalf("closure %s must use the named provider alone", got)
	}
}

func TestClosureNamesWhatTheArchiveLacks(t *testing.T) {
	if _, err := index(t, release).Closure([]string{"absent"}); err == nil || !strings.Contains(err.Error(), "absent") {
		t.Fatalf("closure of an absent package must name it, got %v", err)
	}
	broken := strings.Replace(release, "libbase (>= 2.0)", "libbase (>= 3.0)", 1)
	if _, err := index(t, broken).Closure([]string{"app"}); err == nil || !strings.Contains(err.Error(), "libbase (>= 3.0)") {
		t.Fatalf("closure must name the unmet relation, got %v", err)
	}
}
