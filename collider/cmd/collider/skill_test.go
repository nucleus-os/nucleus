package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

// The committed Collider skill must be what the command tree renders, so a
// command or flag change that leaves the skill behind fails here.
func TestColliderSkillIsCurrent(t *testing.T) {
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	for path, want := range renderSkill(rootCommand()) {
		got, err := os.ReadFile(filepath.Join(workspace, skillRoot, filepath.FromSlash(path)))
		if err != nil {
			t.Fatalf("%s: %v; run collider generate collider-skill", path, err)
		}
		if !bytes.Equal(got, append(bytes.TrimRight(want, "\n"), '\n')) {
			t.Fatalf("%s differs from the command tree; run collider generate collider-skill", path)
		}
	}
}
