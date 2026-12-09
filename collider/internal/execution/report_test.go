package execution

import (
	"bytes"
	"strings"
	"testing"
)

func TestTaskOutputScrubsSplitSecretsAndPrefixesWorkflowCommands(t *testing.T) {
	var log, console bytes.Buffer
	report := &Report{Output: &console, Actions: true, Secrets: []string{"private-value"}}
	output := &taskOutput{task: "build", log: &log, report: report}
	for _, chunk := range []string{"private-", "value\n::error::child annotation\n"} {
		if _, err := output.Write([]byte(chunk)); err != nil {
			t.Fatal(err)
		}
	}
	if strings.Contains(log.String()+console.String(), "private-value") {
		t.Fatal("secret was not scrubbed")
	}
	if console.String() != "[\"build\"] [redacted]\n[\"build\"] ::error::child annotation\n" {
		t.Fatalf("unexpected console output: %q", console.String())
	}
}
