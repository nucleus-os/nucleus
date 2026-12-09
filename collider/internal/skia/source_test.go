package skia

import "testing"

func TestParseDEPSReadsPinnedGitCheckouts(t *testing.T) {
	deps, err := ParseDEPS([]byte(`deps = {
  "buildtools"                            : "https://chromium.googlesource.com/chromium/src/buildtools.git@b138e6ce86ae843c42a1a08f37903207bebcca75",
  "third_party/externals/zlib"            : "https://chromium.googlesource.com/chromium/src/third_party/zlib@646b7f569718921d7d4b5b8e22572ff6c76f2596",
  'bin': {
    'packages': [{'package': 'skia/tools/gn/${{platform}}', 'version': 'git_revision:1'}],
  },
}`))
	if err != nil {
		t.Fatal(err)
	}
	if len(deps) != 2 || deps[1].Path != "third_party/externals/zlib" || deps[1].Commit != "646b7f569718921d7d4b5b8e22572ff6c76f2596" {
		t.Fatalf("unexpected dependencies %+v", deps)
	}
	if _, err := ParseDEPS([]byte(`  "../escape": "https://example.com/x@646b7f569718921d7d4b5b8e22572ff6c76f2596",`)); err == nil {
		t.Fatal("accepted a dependency outside the Skia tree")
	}
}
