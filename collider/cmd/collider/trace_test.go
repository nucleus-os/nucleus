package main

import (
	"strings"
	"testing"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

func TestTraceSources(t *testing.T) {
	for _, test := range []struct {
		args string
		want task.TraceSources
		fail bool
	}{
		{"", task.TraceSources{}, false},
		{"--trace", task.TraceSources{Markers: true}, false},
		{"--trace --trace-markers=false", task.TraceSources{}, false},
		{"--trace --trace-passes", task.TraceSources{Markers: true, Passes: true}, false},
		{"--trace --trace-stacks --trace-gpu-state", task.TraceSources{Markers: true, CallStacks: true, GPUState: true}, false},
		{"--trace --trace-markers=false --trace-passes", task.TraceSources{}, true},
		{"--trace-passes", task.TraceSources{}, true},
		{"--trace-stacks", task.TraceSources{}, true},
		{"--trace-gpu-state", task.TraceSources{}, true},
		{"--trace-markers=false", task.TraceSources{}, true},
	} {
		cmd := &cobra.Command{}
		var trace traceOptions
		trace.bind(cmd, "")
		if err := cmd.ParseFlags(strings.Fields(test.args)); err != nil {
			t.Fatal(err)
		}
		err := trace.validate(cmd)
		if (err != nil) != test.fail || !test.fail && (trace.enabled != (test.args != "") || trace.selected() != test.want) {
			t.Errorf("%s: got %+v, error %v", test.args, trace, err)
		}
	}
}
