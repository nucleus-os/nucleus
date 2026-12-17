package main

import (
	"compress/gzip"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"maps"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
)

// The report names every suspension with its owner and condition, counts
// what each leaves outstanding, and gives one line for each missing producer
// with a path to it, however many tasks wait on it.
func TestTheCoverageReportNamesWhatIsOutstandingAndWhy(t *testing.T) {
	var full strings.Builder
	reportCoverage(&full, cijobs.Coverage{Selected: 7})
	if full.String() != "Hosted coverage: all 7 hosted tasks are selected.\n" {
		t.Fatalf("full coverage reports %q", full.String())
	}
	paused := cijobs.Suspension{Role: "macos-arm64", Owner: "an owner", Reason: "the image lacks the compiler", Resume: "the image carries it"}
	missing := "the store lacks generate and its role macos-arm64 is suspended: the image lacks the compiler"
	coverage := cijobs.Coverage{
		Suspensions: []cijobs.Suspension{paused},
		Selected:    3,
		Suspended: []cijobs.Root{
			{Task: "generate", State: cijobs.Suspended, Reason: paused.Statement()},
			{Task: "tests.macos", State: cijobs.Suspended, Reason: paused.Statement()},
		},
		Blocked: []cijobs.Root{
			{Task: "library.linux", State: cijobs.Blocked, Path: []string{"library.linux", "generate"}, Reason: missing},
			{Task: "tests.linux", State: cijobs.Blocked, Path: []string{"tests.linux", "library.linux", "generate"}, Reason: missing},
		},
	}
	var partial strings.Builder
	reportCoverage(&partial, coverage)
	report := partial.String()
	for _, want := range []string{
		"3 of 7 hosted tasks are selected; 2 are suspended and 2 blocked.",
		"- the macos-arm64 role is suspended: the image lacks the compiler (2 tasks outstanding). Owner: an owner. Resumes when: the image carries it\n",
		"- blocked: generate (2 tasks, such as library.linux → generate). " + missing + "\n",
	} {
		if !strings.Contains(report, want) {
			t.Errorf("the report lacks %q:\n%s", want, report)
		}
	}
	if strings.Count(report, "- blocked:") != 1 {
		t.Errorf("one missing producer has several lines:\n%s", report)
	}
}

func TestHostedKeysFitOneEnvironmentVariable(t *testing.T) {
	keys := make(map[string]string)
	for i := range 1800 {
		name := fmt.Sprintf("framework.Module%d.objects.release.linux-x86_64", i)
		keys[name] = fmt.Sprintf("%x", sha256.Sum256([]byte(name)))
	}
	var output strings.Builder
	if err := writeOutputs(&output, nil, nil, nil, keys); err != nil {
		t.Fatal(err)
	}
	line, ok := strings.CutPrefix(output.String(), "jobs=[]\nshares={}\nreproduce=[]\nsweep=[]\nkeys=")
	if !ok || strings.Count(line, "\n") != 1 || len("KEYS=")+len(line) > 128*1024 {
		t.Fatalf("invalid job output or oversized environment entry (%d bytes)", output.Len())
	}
	reader, err := gzip.NewReader(base64.NewDecoder(base64.StdEncoding, strings.NewReader(line)))
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	var got map[string]string
	if err := json.NewDecoder(reader).Decode(&got); err != nil || !maps.Equal(keys, got) {
		t.Fatalf("key map did not round trip: %v", err)
	}
}
