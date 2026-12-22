package main

import (
	"strings"
	"testing"
)

func TestABranchNamesItsPreviews(t *testing.T) {
	for branch, want := range map[string]string{
		"gestures":                      "gestures",
		"feature/Pinch_Zoom":            "pinch-zoom",
		"fix/123-wheel--scroll.":        "wheel-scroll",
		"release/2026":                  "",
		strings.Repeat("a", 39) + "-bc": strings.Repeat("a", 39),
	} {
		if got := previewName(branch); got != want {
			t.Errorf("%q is called %q, want %q", branch, got, want)
		}
	}
}
