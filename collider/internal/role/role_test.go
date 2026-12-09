package role

import "testing"

func TestPackageDeclarations(t *testing.T) {
	for _, test := range []struct {
		declared, observed string
		match              bool
	}{
		{"2.43", "2.43-2ubuntu2.8", true},
		{"2.43", "2.44-1", false},
		{"1:21.1.8-6ubuntu1", "1:21.1.8-6ubuntu1", true},
		{"1:21.1.8-6ubuntu1", "1:21.1.8-6ubuntu2", false},
		{"2.43", "not installed", false},
	} {
		if got := matches(test.declared, test.observed); got != test.match {
			t.Errorf("declared %s, installed %s: match %v, want %v", test.declared, test.observed, got, test.match)
		}
	}
}
