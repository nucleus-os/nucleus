package cxxinterop

import (
	"strings"
	"testing"
)

func TestExpandContentsLinksEveryHeading(t *testing.T) {
	source := "---\ntitle: T\n---\n\n" + placeholder + "\n\n## Getting Started\n\n### C++ `std::vector` & Swift\n"
	got, err := expandContents(source)
	if err != nil {
		t.Fatal(err)
	}
	want := "## Table of Contents\n\n- [Getting Started](#getting-started)\n  - [C++ `std::vector` & Swift](#c-stdvector-swift)"
	if !strings.Contains(got, want) || strings.Contains(got, "{:toc}") {
		t.Fatalf("expanded contents:\n%s", got)
	}
}
