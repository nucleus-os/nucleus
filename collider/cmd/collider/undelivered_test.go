package main

import (
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cijobs"
)

// A revision that cannot be released names each platform it lacks.
func TestAnUnqualifiedRevisionNamesWhatItLacks(t *testing.T) {
	err := unqualified("revision", &cijobs.Undelivered{Waiting: &cijobs.Waiting{
		Revision: "revision", Lacks: map[string]string{"Windows": "failed", "macOS": "untested"},
	}})
	if want := "macOS is untested, Windows is failed"; !strings.HasSuffix(err.Error(), want) {
		t.Errorf("got %v, want %s", err, want)
	}
}
