package plan

import (
	"context"
	"strings"
	"testing"
)

// sealedMac is a Mac whose system volume is sealed: it applies profiles,
// the authenticated root is on and /bin/sh starts bash.
func sealedMac() mac {
	return mac{
		confines: func(context.Context) bool { return true },
		status: func(context.Context, ...string) (string, bool) {
			return "Authenticated Root status: enabled\n", true
		},
		shell: func() (string, bool) { return "/bin/bash", true },
	}
}

func TestMacCapabilitiesNameWhatAHostLacks(t *testing.T) {
	lacking := func(host mac) map[string]string {
		lacks := map[string]string{}
		for _, fact := range host.capabilities(t.Context()) {
			if !fact.Matches {
				lacks[fact.Name] = fact.Observed
			}
		}
		return lacks
	}
	if lacks := lacking(sealedMac()); len(lacks) != 0 {
		t.Fatalf("a sealed Mac lacks %v", lacks)
	}

	unprotected := sealedMac()
	unprotected.status = func(context.Context, ...string) (string, bool) {
		return "Authenticated Root status: disabled\n", true
	}
	if lacks := lacking(unprotected); len(lacks) != 1 || lacks[AuthenticatedRoot] != "disabled" {
		t.Errorf("a Mac with the authenticated root off lacks %v", lacks)
	}

	silent := sealedMac()
	silent.status = func(context.Context, ...string) (string, bool) { return "", false }
	if lacks := lacking(silent); len(lacks) != 1 || lacks[AuthenticatedRoot] != "unknown" {
		t.Errorf("a Mac whose authenticated root cannot be read lacks %v", lacks)
	}

	other := sealedMac()
	other.shell = func() (string, bool) { return "/bin/zsh", true }
	if lacks := lacking(other); len(lacks) != 1 || lacks[SystemShell] != "starts /bin/zsh" {
		t.Errorf("a Mac whose /bin/sh starts zsh lacks %v", lacks)
	}
}

// An unsealed Mac builds, under keys of its own, and holds no declared key:
// what it would publish assumes a system volume nothing holds it to.
func TestAnUnsealedMacBuildsButHoldsNoDeclaredKey(t *testing.T) {
	unsealed := sealedMac()
	unsealed.status = func(context.Context, ...string) (string, bool) { return "status: disabled\n", true }
	if unsealed.sealed(t.Context()) {
		t.Fatal("a Mac with the authenticated root off reads as sealed")
	}
	if err := unsealed.confined(t.Context(), false); err != nil {
		t.Errorf("an unsealed Mac cannot build under its own keys: %v", err)
	}
	err := unsealed.confined(t.Context(), true)
	if err == nil || !strings.Contains(err.Error(), AuthenticatedRoot) {
		t.Errorf("an unsealed Mac holding declared keys reports %v, want the authenticated root named", err)
	}

	bare := sealedMac()
	bare.confines = func(context.Context) bool { return false }
	if !bare.sealed(t.Context()) {
		t.Error("a sealed Mac without sandbox-exec reads as unsealed")
	}
	if err := bare.confined(t.Context(), false); err == nil || !strings.Contains(err.Error(), SandboxExec) {
		t.Errorf("a Mac that applies no profile reports %v, want sandbox-exec named", err)
	}
}
