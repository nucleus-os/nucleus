package main

import (
	"errors"
	"fmt"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Launches and test lanes select the same recording. Only an explicit
// request may change the GPU commands or interrupt the sampled threads.
type traceOptions struct {
	enabled bool
	sources task.TraceSources
}

func (o *traceOptions) bind(command *cobra.Command, description string) {
	flags := command.Flags()
	flags.BoolVar(&o.enabled, "trace", false, description)
	flags.BoolVar(&o.sources.Markers, "trace-markers", true, "With --trace, include application markers. Use =false for a kernel trace without application instrumentation")
	flags.BoolVar(&o.sources.Passes, "trace-passes", false, "With --trace, insert Vulkan timestamp queries around the renderer's passes and report their durations in markers")
	flags.BoolVar(&o.sources.GPUState, "trace-gpu-state", false, "With --trace, poll NVIDIA clocks and state through nvidia-smi")
	flags.BoolVar(&o.sources.CallStacks, "trace-stacks", false, "With --trace, sample call stacks. A sample can stop a thread for milliseconds")
}

func (o traceOptions) selected() task.TraceSources {
	if !o.enabled {
		return task.TraceSources{}
	}
	return o.sources
}

func (o traceOptions) validate(cmd *cobra.Command) error {
	if !o.enabled {
		for _, flag := range []string{"trace-markers", "trace-passes", "trace-gpu-state", "trace-stacks"} {
			if cmd.Flags().Changed(flag) {
				return fmt.Errorf("--%s requires --trace", flag)
			}
		}
	}
	if o.sources.Passes && !o.sources.Markers {
		return errors.New("--trace-passes requires application markers")
	}
	return nil
}
