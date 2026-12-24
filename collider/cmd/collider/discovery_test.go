package main

import (
	"archive/tar"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/sdkcandidate"
	"github.com/nucleus-os/nucleus/collider/internal/sdkformat"
)

func TestCandidateDiscovery(t *testing.T) {
	dir := t.TempDir()
	archive := filepath.Join(dir, "release.tar")
	file, err := os.Create(archive)
	if err != nil {
		t.Fatal(err)
	}
	w := tar.NewWriter(file)
	key := strings.Repeat("a", 64)
	sum := "sha256:" + key
	record, _ := json.Marshal(sdkformat.Record{Assets: []sdkformat.Asset{{Platform: "Linux", Name: "NucleusLinux.xcframework.zip", Checksum: key}}})
	if err := w.WriteHeader(&tar.Header{Name: sdkformat.RecordFile, Size: int64(len(record))}); err != nil {
		t.Fatal(err)
	}
	if _, err := w.Write(record); err != nil {
		t.Fatal(err)
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}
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
	if err := discovery(archive, sum, v); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dir, "candidate.json"))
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
	if discovery(archive, sum, v) == nil {
		t.Fatal("accepted unrelated verdict")
	}
}
