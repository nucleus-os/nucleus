package main

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"maps"
	"strings"
	"sync"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/product"
)

// The report names every suspension with its owner and condition, counts
// what each leaves outstanding, and gives one line for each missing producer
// with a path to it, however many tasks wait on it.
func TestTheCoverageReportNamesWhatIsOutstandingAndWhy(t *testing.T) {
	var full strings.Builder
	reportCoverage(&full, cijobs.Coverage{Selected: 7}, []cijobs.Release{{Name: "release"}})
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
	reportCoverage(&partial, coverage, []cijobs.Release{{Name: "release", Held: paused.Statement()}, {Name: "notes"}})
	report := partial.String()
	for _, want := range []string{
		"3 of 7 hosted tasks are selected; 2 are suspended and 2 blocked.",
		"- the macos-arm64 role is suspended: the image lacks the compiler (2 tasks outstanding). Owner: an owner. Resumes when: the image carries it\n",
		"- blocked: generate (2 tasks, such as library.linux → generate). " + missing + "\n",
		"- held: release is not published. " + paused.Statement() + "\n",
	} {
		if !strings.Contains(report, want) {
			t.Errorf("the report lacks %q:\n%s", want, report)
		}
	}
	if strings.Count(report, "- blocked:") != 1 {
		t.Errorf("one missing producer has several lines:\n%s", report)
	}
	if strings.Contains(report, "notes") {
		t.Errorf("a release the run may publish is reported held:\n%s", report)
	}
}

// The workflow reads each output as a matrix or a list: the roles whose own
// checks run, the suspended roles it only looks at, and the releases a sweep
// fetches, with nothing held among them.
func TestThePlanOutputsNameChecksProbesAndFetches(t *testing.T) {
	decided := hostedPlan{
		Jobs:      []cijobs.Job{{Name: "linux-x86_64", Role: "linux-x86_64", Runner: "ubuntu-26.04", Tasks: "library", RequestsPerMinute: 1800}},
		Reproduce: []cijobs.Job{{Name: "reproduce-linux-x86_64", Role: "linux-x86_64", Runner: "ubuntu-26.04", Tasks: "library package"}, {Name: "reproduce-linux-x86_64-release-assembly", Role: "linux-x86_64", Runner: "ubuntu-26.04", Tasks: "sdk.release"}},
		Checks:    []cijobs.Host{{Role: "linux-x86_64", Runner: "ubuntu-26.04"}},
		Probes:    []cijobs.Probe{{Host: cijobs.Host{Role: "macos-arm64", Runner: "xcode-27"}, Owner: "an owner", Reason: "a reason", Resume: "a condition"}},
		Releases: []cijobs.Release{
			{Name: "sdk.release", Held: "the macos-arm64 role is suspended: a reason"}, {Name: "notes"},
		},
		Fetches: []cijobs.Fetch{{Host: cijobs.Host{Role: "linux-x86_64", Runner: "ubuntu-26.04"}, Releases: "notes"}},
		Keys:    map[string]string{},
	}
	if !decided.partial() {
		t.Fatal("a plan that holds a release is not partial")
	}
	var output strings.Builder
	if err := writeOutputs(&output, decided); err != nil {
		t.Fatal(err)
	}
	outputs := map[string]string{}
	for line := range strings.Lines(output.String()) {
		name, value, _ := strings.Cut(strings.TrimSuffix(line, "\n"), "=")
		outputs[name] = value
	}
	for name, want := range map[string]string{
		"shares":  `{"linux-x86_64":1800}`,
		"checks":  `[{"role":"linux-x86_64","runner":"ubuntu-26.04"}]`,
		"probes":  `[{"role":"macos-arm64","runner":"xcode-27","owner":"an owner","reason":"a reason","resume":"a condition"}]`,
		"fetches": `[{"role":"linux-x86_64","runner":"ubuntu-26.04","releases":"notes"}]`,
		// Each role's jobs are a matrix of their own, empty for a role
		// with none.
		"jobs-linux-x86_64": `[{"name":"linux-x86_64","role":"linux-x86_64","runner":"ubuntu-26.04","tasks":"library","shared":"","requestsPerMinute":1800}]`,
		"jobs-macos-arm64":  `[]`,
		// What a role's reproduction job repeats is the task names it
		// resolves, and nothing for a role with none.
		"reproduce-linux-x86_64": `[{"name":"reproduce-linux-x86_64","role":"linux-x86_64","runner":"ubuntu-26.04","tasks":"library package","shared":"","requestsPerMinute":0},{"name":"reproduce-linux-x86_64-release-assembly","role":"linux-x86_64","runner":"ubuntu-26.04","tasks":"sdk.release","shared":"","requestsPerMinute":0}]`,
		"reproduce-macos-arm64":  ``,
	} {
		if outputs[name] != want {
			t.Errorf("%s=%s, want %s", name, outputs[name], want)
		}
	}
	// A waiting job learns which job to watch for each task: the one that
	// builds it, never one that repeats it.
	var owner map[string]string
	if err := unpack(outputs["producers"], &owner); err != nil || !maps.Equal(owner, map[string]string{"library": "linux-x86_64"}) {
		t.Errorf("producers names %v: %v", owner, err)
	}
	if (hostedPlan{Releases: []cijobs.Release{{Name: "notes"}}}).partial() {
		t.Fatal("a plan with nothing outstanding is partial")
	}
}

// Every reused product is asked about once, a product the store records is
// proven, and a lookup that fails fails the plan.
func TestThePlanAsksTheStoreForEachReusedProductsReproduction(t *testing.T) {
	stored := func(name string) (product.Metadata, bool) {
		return product.Metadata{TaskKey: name}, name != "absent"
	}
	var mu sync.Mutex
	asked := map[string]int{}
	recorded := func(_ context.Context, metadata product.Metadata) (string, error) {
		mu.Lock()
		defer mu.Unlock()
		asked[metadata.TaskKey]++
		if metadata.TaskKey == "unreachable" {
			return "", errors.New("the registry is away")
		}
		if strings.HasPrefix(metadata.TaskKey, "proven") {
			return "the record of " + metadata.TaskKey, nil
		}
		return "", nil
	}
	var reused []string
	for index := range 40 {
		reused = append(reused, fmt.Sprintf("proven%d", index), fmt.Sprintf("owed%d", index))
	}
	proven, err := reproductions(t.Context(), reused, stored, recorded)
	if err != nil || len(proven) != 80 {
		t.Fatalf("%d answers, %v", len(proven), err)
	}
	for _, name := range reused {
		want := ""
		if strings.HasPrefix(name, "proven") {
			want = "the record of " + name
		}
		if asked[name] != 1 || proven[name] != want {
			t.Errorf("%s was asked %d times and its record is %q", name, asked[name], proven[name])
		}
	}
	if _, err := reproductions(t.Context(), []string{"proven", "unreachable"}, stored, recorded); err == nil || !strings.Contains(err.Error(), "unreachable") {
		t.Fatalf("a failed lookup planned: %v", err)
	}
	if _, err := reproductions(t.Context(), []string{"absent"}, stored, recorded); err == nil || !strings.Contains(err.Error(), "absent") {
		t.Fatalf("a reused task without a product planned: %v", err)
	}
}

func TestHostedKeysFitOneEnvironmentVariable(t *testing.T) {
	keys := make(map[string]string)
	for i := range 1800 {
		name := fmt.Sprintf("framework.Module%d.objects.release.linux-x86_64", i)
		keys[name] = fmt.Sprintf("%x", sha256.Sum256([]byte(name)))
	}
	var output strings.Builder
	if err := writeOutputs(&output, hostedPlan{Keys: keys}); err != nil {
		t.Fatal(err)
	}
	before, line, ok := strings.Cut(output.String(), "\nkeys=")
	if !ok || !strings.HasPrefix(before, "shares={}\nsweep=[]\nchecks=[]\nprobes=[]\nfetches=[]\njobs-linux-x86_64=[]\njobs-macos-arm64=[]\njobs-windows-x86_64=[]\nreproduce-linux-x86_64=[]\nreproduce-macos-arm64=\nreproduce-windows-x86_64=\nproducers=") ||
		strings.Count(line, "\n") != 1 || len("KEYS=")+len(line) > 128*1024 {
		t.Fatalf("invalid job output or oversized environment entry (%d bytes)", output.Len())
	}
	var got map[string]string
	if err := unpack(line, &got); err != nil || !maps.Equal(keys, got) {
		t.Fatalf("key map did not round trip: %v", err)
	}
}
