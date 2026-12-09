package framework

import (
	"strings"
	"testing"
)

func TestFoundationIsLayered(t *testing.T) {
	if err := Foundation.Check(); err != nil {
		t.Fatal(err)
	}
}

func TestAnUpwardImportNamesBothFrameworks(t *testing.T) {
	graph := Graph{Frameworks: []Framework{
		{Name: "Lower", Imports: []string{"Upper"}},
		{Name: "Upper"},
	}}
	err := graph.Check()
	if err == nil || !strings.Contains(err.Error(), "Lower imports Upper") {
		t.Fatalf("Check() = %v, want an error naming Lower and Upper", err)
	}
}

func TestClosureIsLowestFirst(t *testing.T) {
	imports, err := Foundation.closure([]string{"NucleusFoundation"})
	if err != nil {
		t.Fatal(err)
	}
	want := "NucleusTypes NucleusSynchronization NucleusDiagnostics NucleusAppHostProtocols NucleusFoundation"
	if got := strings.Join(imports, " "); got != want {
		t.Fatalf("closure = %q, want %q", got, want)
	}
}
