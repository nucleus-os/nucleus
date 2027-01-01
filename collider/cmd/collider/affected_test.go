package main

import (
	"bytes"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/affected"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
)

func TestIterationKeepsStressWhenEvidenceIsMissingOrTheSuiteChanged(t *testing.T) {
	host, err := role.Host()
	if err != nil {
		t.Skip(err)
	}
	lane := "test.FrameExecutionTests." + host
	for _, test := range []struct {
		module string
		state  affected.State
		full   bool
	}{
		{"FrameExecution", affected.Unchanged, false},
		{"FrameExecution", affected.Unknown, true},
		{"FrameExecutionTests", "", true},
	} {
		report := affected.Report{
			Modules: []affected.Module{{Name: test.module, Interface: test.state}},
			Lanes:   []affected.Lane{{Name: lane, Role: host, Group: affected.Direct}},
		}
		focusIteration(&report, host)
		var out bytes.Buffer
		writeAffected(&out, report, false)
		if (len(laneSkips(report)[lane]) == 0) != test.full ||
			strings.Contains(out.String(), "full lane: collider test FrameExecutionTests.") == test.full {
			t.Fatalf("%+v: %s", test, out.String())
		}
	}
}

// A change that reaches the SDK selects its check, though no lane does.
func TestChangedRunsTheSDKCheckItReaches(t *testing.T) {
	host, err := role.Host()
	if err != nil {
		t.Skip(err)
	}
	report := affected.Report{
		Lanes: []affected.Lane{
			{Name: "test.direct", Role: host, Group: affected.Direct},
			{Name: "test.downstream", Role: host, Group: affected.Downstream},
		},
		Checks: []string{"sdk.release-check." + host},
	}
	if names := chosen(report, host, false); !slices.Equal(names, []string{"test.direct", report.Checks[0]}) {
		t.Errorf("a changed run selects %v", names)
	}
	var output bytes.Buffer
	writeAffected(&output, report, false)
	if !strings.Contains(output.String(), report.Checks[0]) {
		t.Errorf("the report leaves out the check:\n%s", output.String())
	}
}
