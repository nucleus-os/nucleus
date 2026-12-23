package main

import (
	"bytes"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/affected"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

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
