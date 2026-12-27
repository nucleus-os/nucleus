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

// The workflows make their jobs from the outputs: the parts of a matrix and
// what each does, and the whole job of a role with one machine.
func TestThePlanOutputsNameTheJobsOfAWorkflow(t *testing.T) {
	decided := hostedPlan{
		Jobs: []cijobs.Job{
			{Name: "linux (tests)", Part: "tests", Role: "linux-x86_64", Runner: "ubuntu-26.04", Tasks: "library", RequestsPerMinute: 1800},
			{Name: "windows", Role: "windows-x86_64", Runner: "windows-2025-vs2026", Tasks: "app", RequestsPerMinute: 900},
		},
		Reproduce: []cijobs.Job{
			{Name: "reproduce (linux)", Part: "linux", Role: "linux-x86_64", Runner: "ubuntu-26.04", Tasks: "library package"},
			{Name: "reproduce (macos)", Part: "macos", Role: "macos-arm64", Runner: "xcode-27", Tasks: "docs"},
		},
		Keys: map[string]string{},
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
		"shares":      `{"linux (tests)":1800,"windows":900}`,
		"linux-parts": `["tests"]`,
		"linux-jobs":  `{"tests":{"name":"linux (tests)","part":"tests","role":"linux-x86_64","runner":"ubuntu-26.04","tasks":"library","shared":"","requestsPerMinute":1800}}`,
		// A role without work has no job.
		"macos":           `null`,
		"windows":         `{"name":"windows","part":"","role":"windows-x86_64","runner":"windows-2025-vs2026","tasks":"app","shared":"","requestsPerMinute":900}`,
		"reproduce-parts": `["linux","macos"]`,
		"reproduce-jobs": `{"linux":{"name":"reproduce (linux)","part":"linux","role":"linux-x86_64","runner":"ubuntu-26.04","tasks":"library package","shared":"","requestsPerMinute":0},` +
			`"macos":{"name":"reproduce (macos)","part":"macos","role":"macos-arm64","runner":"xcode-27","tasks":"docs","shared":"","requestsPerMinute":0}}`,
	} {
		if outputs[name] != want {
			t.Errorf("%s=%s, want %s", name, outputs[name], want)
		}
	}
	// A waiting job learns which job to watch for each task: the one that
	// builds it, never one that repeats it.
	var owner map[string]string
	if err := unpack(outputs["producers"], &owner); err != nil || !maps.Equal(owner, map[string]string{"library": "linux (tests)", "app": "windows"}) {
		t.Errorf("producers names %v: %v", owner, err)
	}

	// The workflow has one job for the Mac, so a second is no plan of it.
	decided.Jobs = []cijobs.Job{{Name: "macos", Role: "macos-arm64"}, {Name: "macos (tests)", Role: "macos-arm64"}}
	if err := writeOutputs(&output, decided); err == nil {
		t.Error("two Mac jobs were written")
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
	if !ok || !strings.HasPrefix(before, "shares={}\nlinux-parts=[]\nlinux-jobs={}\nmacos=null\nwindows=null\nreproduce-parts=[]\nreproduce-jobs={}\ntests=null\nproducers=") ||
		strings.Count(line, "\n") != 1 || len("KEYS=")+len(line) > 128*1024 {
		t.Fatalf("invalid job output or oversized environment entry (%d bytes)", output.Len())
	}
	var got map[string]string
	if err := unpack(line, &got); err != nil || !maps.Equal(keys, got) {
		t.Fatalf("key map did not round trip: %v", err)
	}
}
