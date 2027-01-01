package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cijobs"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkcandidate"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
)

func TestCandidateDiscovery(t *testing.T) {
	path := filepath.Join(t.TempDir(), "candidate.json")
	key := strings.Repeat("a", 64)
	sum := "sha256:" + key
	record := sdkformat.Record{Assets: []sdkformat.Asset{{Platform: "Linux", Name: "BitmeadowLinux.xcframework.zip", Checksum: key}}}
	v := judged{Candidate: sum}
	v.Revision, v.Run, v.Attempt = strings.Repeat("b", 40), 7, 1
	t.Setenv("GITHUB_RUN_ID", "7")
	t.Setenv("GITHUB_RUN_ATTEMPT", "2")
	t.Setenv("GITHUB_SHA", v.Revision)
	t.Setenv("GITHUB_REPOSITORY", sdkcandidate.Repository)
	t.Setenv("GITHUB_EVENT_NAME", "push")
	for _, p := range catalog.Platforms {
		verdict := cijobs.Verdict{Release: p.Package, Standing: cijobs.StandingUntested}
		if p.Name == "linux" {
			verdict.Standing = cijobs.StandingTested
			verdict.Qualification = &cijobs.Qualification{Release: p.Package, Inputs: []cijobs.Evidence{{Task: p.Package, Key: key, Product: sum, Outputs: map[string]string{"release": sum}}}}
		}
		v.Verdicts = append(v.Verdicts, verdict)
	}
	if err := discovery(path, sum, record, v); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var index sdkcandidate.Index
	if err := json.Unmarshal(data, &index); err != nil {
		t.Fatal(err)
	}
	if index.Attempt != 2 || index.VerdictAttempt != 1 || index.Targets["macos"].Digest != "" || index.Targets["linux"].Digest != sum || index.Validate(index.Expires) == nil {
		t.Fatalf("bad partial attempt %+v", index)
	}
	index.Targets["macos"] = index.Targets["linux"]
	if index.Validate(time.Now()) == nil {
		t.Fatal("accepted Linux assets for Mac")
	}
	t.Setenv("GITHUB_RUN_ID", "8")
	if discovery(path, sum, record, v) == nil {
		t.Fatal("accepted unrelated verdict")
	}
}
