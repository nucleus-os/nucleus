package main

import (
	"os/exec"
	"runtime"
	"strings"
	"testing"
)

// TestCredentialsLeaveTheEnvironment hands Collider every credential it
// accepts and requires each one in hand, and none in the environment of a
// process started afterwards.
func TestCredentialsLeaveTheEnvironment(t *testing.T) {
	names := []string{
		"COLLIDER_REGISTRY_TOKEN", "COLLIDER_COVERAGE_TOKEN", "ACTIONS_RUNTIME_TOKEN",
		"ACTIONS_ID_TOKEN_REQUEST_TOKEN", "GH_TOKEN", "GITHUB_TOKEN",
	}
	for _, name := range names {
		t.Setenv(name, "secret-of-"+name)
	}
	t.Setenv("COLLIDER_REGISTRY_USER", "someone")

	taken := takeCredentials()
	want := credentials{
		registry: "secret-of-COLLIDER_REGISTRY_TOKEN",
		coverage: "secret-of-COLLIDER_COVERAGE_TOKEN",
		runtime:  "secret-of-ACTIONS_RUNTIME_TOKEN",
		identity: "secret-of-ACTIONS_ID_TOKEN_REQUEST_TOKEN",
		github:   "secret-of-GH_TOKEN",
	}
	if taken != want {
		t.Fatalf("took %+v, want %+v", taken, want)
	}

	list := exec.CommandContext(t.Context(), "env")
	if runtime.GOOS == "windows" {
		list = exec.CommandContext(t.Context(), "cmd", "/c", "set")
	}
	out, err := list.Output()
	if err != nil {
		t.Fatal(err)
	}
	inherited := strings.ReplaceAll(string(out), "\r\n", "\n")
	if strings.Contains(inherited, "secret-of-") {
		t.Fatalf("a process Collider started inherited a credential:\n%s", inherited)
	}
	if !strings.Contains(inherited, "COLLIDER_REGISTRY_USER=someone\n") {
		t.Fatalf("a process Collider started lost a variable that is no credential:\n%s", inherited)
	}

	// With GH_TOKEN absent, GITHUB_TOKEN is the credential.
	t.Setenv("GITHUB_TOKEN", "the-other")
	if taken := takeCredentials(); taken.github != "the-other" {
		t.Fatalf("took %q for GitHub, want GITHUB_TOKEN's value", taken.github)
	}
}
