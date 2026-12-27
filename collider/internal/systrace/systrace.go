// Package systrace records a system trace of a Nucleus session: Perfetto's
// traced_probes reads the kernel's scheduling, DRM vblank, dma-fence, and
// CPU events, and the atrace markers Nucleus writes to tracefs's
// trace_marker when NUCLEUS_TRACE_MARKERS=1, which the swift-tracy bridge
// turns its zones, plots, and messages into. Both land on the kernel's
// clock in one file Perfetto's UI and trace processor read.
package systrace

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Variables makes the process's instrumentation match the recording.
func Variables(s task.TraceSources) []string {
	flag := func(enabled bool) string {
		if enabled {
			return "1"
		}
		return "0"
	}
	return []string{"NUCLEUS_TRACE_MARKERS=" + flag(s.Markers), "NUCLEUS_TRACE_PASSES=" + flag(s.Passes)}
}

const (
	perfetto      = "/usr/bin/perfetto"
	consumer      = "/run/perfetto/traced-consumer.sock"
	traceMarker   = "/sys/kernel/tracing/trace_marker"
	installStamp  = "/usr/local/share/nucleus/system-tracing.sha256"
	installAdvice = "; run sudo tools/system-tracing/install $USER"
)

// Ready reports why this machine cannot record a system trace: Perfetto
// missing, its services or traced_perf not running, the consumer socket or trace_marker
// not writable by this user, or an installation of tools/system-tracing
// missing or older than the workspace's.
func Ready(workspace string, requested task.TraceSources) error {
	installed, err := os.ReadFile(installStamp)
	if err != nil {
		return fmt.Errorf("system tracing is not installed%s", installAdvice)
	}
	sources, err := Sums(filepath.Join(workspace, "tools", "system-tracing"))
	if err != nil {
		return err
	}
	if string(installed) != sources {
		return fmt.Errorf("the system tracing installed on this machine is older than tools/system-tracing%s", installAdvice)
	}
	if _, err := os.Stat(perfetto); err != nil {
		return fmt.Errorf("%s is missing%s", perfetto, installAdvice)
	}
	if err := writable(consumer); err != nil {
		return fmt.Errorf("traced's consumer socket %s is not writable by this user (is traced running?)%s", consumer, installAdvice)
	}
	if requested.Markers {
		if err := writable(traceMarker); err != nil {
			return fmt.Errorf("%s is not writable by this user%s", traceMarker, installAdvice)
		}
	}
	if requested.CallStacks {
		if err := exec.Command("systemctl", "is-active", "--quiet", "nucleus-traced-perf.service").Run(); err != nil {
			return fmt.Errorf("traced_perf, which samples call stacks, is not running%s", installAdvice)
		}
	}
	return nil
}

// Sums is sha256sum's output for every regular file in directory, in byte
// order of name, as the installers under tools/ record what they installed.
func Sums(directory string) (string, error) {
	entries, err := os.ReadDir(directory)
	if err != nil {
		return "", err
	}
	var sums strings.Builder
	for _, entry := range entries {
		if !entry.Type().IsRegular() {
			continue
		}
		data, err := os.ReadFile(filepath.Join(directory, entry.Name()))
		if err != nil {
			return "", err
		}
		fmt.Fprintf(&sums, "%x  %s\n", sha256.Sum256(data), entry.Name())
	}
	return sums.String(), nil
}

// Config is the trace's Perfetto configuration: what a frame's life
// crosses outside the compositor. Scheduling says what a thread waited
// on; DRM vblank events report retraces; dma-fence events say when
// GPU work signaled; print carries Nucleus's markers; process stats name
// the processes and threads. traced_perf samples the call stacks of the
// session's own processes and its clients a thousand times a second of
// CPU time, kernel frames included, so a slow stretch shows the code that
// ran in it. programs names the executables the traced work can launch
// besides Nucleus's own and kitty.
func Config(s task.TraceSources, programs []string, tracefs string) string {
	var stacks string
	if s.CallStacks {
		var scope strings.Builder
		for _, name := range append([]string{"*Nucleus*", "*nucleus*", "*kitty*"}, programs...) {
			fmt.Fprintf(&scope, "          target_cmdline: %q\n", name)
		}
		stacks = strings.Replace(stackSource, sampledPrograms, scope.String(), 1)
	}
	result := strings.Replace(config, "STACK_SOURCE\n", stacks, 1)
	if !s.Markers {
		result = strings.Replace(result, "      ftrace_events: \"ftrace/print\"\n", "", 1)
	}
	// Preserve the requested instrumentation outside Perfetto's data sources.
	result = fmt.Sprintf("# Graphite pass timestamps requested=%t, GPU state requested=%t\n", s.Passes, s.GPUState) + result
	// The paired display modules register this event at load. Ask traced_probes
	// for it only on kernels that expose it, leaving other captures unchanged.
	const event = "nucleus/nucleus_display"
	var display string
	if info, err := os.Stat(filepath.Join(tracefs, "events", event)); err == nil && info.IsDir() {
		// Perfetto v60 rejects the 32-field display descriptor from v56's
		// dense encoding. Keep the field names inline for these captures.
		display = fmt.Sprintf("      ftrace_events: %q\n      denser_generic_event_encoding: false\n", event)
	}
	return strings.Replace(result, "      DISPLAY_EVENT\n", display, 1)
}

// sampledPrograms stands in stackSource for the programs whose stacks are
// sampled.
const sampledPrograms = "          SAMPLED_PROGRAMS\n"

const stackSource = `data_sources {
  config {
    name: "linux.perf"
    target_buffer: 2
    perf_event_config {
      timebase { frequency: 1000 timestamp_clock: PERF_CLOCK_MONOTONIC }
      callstack_sampling {
        scope {
          SAMPLED_PROGRAMS
        }
        kernel_frames: true
      }
      ring_buffer_pages: 2048
    }
  }
}
`

const config = `buffers { size_kb: 262144 fill_policy: RING_BUFFER }
buffers { size_kb: 4096 fill_policy: RING_BUFFER }
buffers { size_kb: 262144 fill_policy: RING_BUFFER }
data_sources {
  config {
    name: "linux.ftrace"
    target_buffer: 0
    ftrace_config {
      ftrace_events: "sched/sched_switch"
      ftrace_events: "sched/sched_waking"
      ftrace_events: "sched/sched_wakeup_new"
      ftrace_events: "sched/sched_process_exit"
      ftrace_events: "sched/sched_process_free"
      ftrace_events: "task/task_newtask"
      ftrace_events: "task/task_rename"
      ftrace_events: "power/cpu_frequency"
      ftrace_events: "power/cpu_idle"
      ftrace_events: "drm/drm_vblank_event"
      DISPLAY_EVENT
      ftrace_events: "drm/drm_vblank_event_queued"
      ftrace_events: "drm/drm_vblank_event_delivered"
      ftrace_events: "dma_fence/*"
      ftrace_events: "ftrace/print"
      compact_sched { enabled: true }
      buffer_size_kb: 16384
      drain_period_ms: 250
    }
  }
}
data_sources {
  config {
    name: "linux.process_stats"
    target_buffer: 1
    process_stats_config { scan_all_processes_on_start: true }
  }
}
STACK_SOURCE
write_into_file: true
file_write_period_ms: 1000
flush_period_ms: 5000
`

// Recording is a system trace being written.
type Recording struct {
	Path    string
	command *exec.Cmd
	done    chan error
	gpu     *gpuSampler
}

// Start records a system trace into path, beside the configuration it
// records, and returns once every data source has started, so what runs
// after it is in the trace. renderNode is the DRM render node of the GPU
// the traced work renders on, or empty for the GPU that drives the
// console, whose state samplers can include. programs are the executables,
// besides Nucleus's own, whose call stacks they can include.
func Start(ctx context.Context, path, renderNode string, sources task.TraceSources, programs []string) (*Recording, error) {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return nil, err
	}
	configPath := filepath.Join(filepath.Dir(path), "config.pbtxt")
	if err := os.WriteFile(configPath, []byte(Config(sources, programs, "/sys/kernel/tracing")), 0o644); err != nil {
		return nil, err
	}
	started, notify, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	defer started.Close()
	log, err := os.Create(strings.TrimSuffix(path, filepath.Ext(path)) + ".log")
	if err != nil {
		notify.Close()
		return nil, err
	}
	defer log.Close()
	// The recording outlives ctx's cancellation long enough to be stopped
	// and finish its file.
	command := exec.Command(perfetto, "--txt", "-c", configPath, "-o", path, "--notify-fd", "3")
	command.ExtraFiles = []*os.File{notify}
	command.Stdout, command.Stderr = log, log
	if err := command.Start(); err != nil {
		notify.Close()
		return nil, fmt.Errorf("start perfetto: %w", err)
	}
	notify.Close()
	recording := &Recording{Path: path, command: command, done: make(chan error, 1)}
	go func() { recording.done <- command.Wait() }()
	status := make(chan byte, 1)
	go func() {
		var buffer [1]byte
		if n, _ := started.Read(buffer[:]); n == 1 {
			status <- buffer[0]
		} else {
			status <- 0xff
		}
	}()
	select {
	case code := <-status:
		if code != 0 {
			recording.Stop()
			return nil, fmt.Errorf("perfetto did not start tracing (status %d); its log is %s", code, log.Name())
		}
	case err := <-recording.done:
		return nil, fmt.Errorf("perfetto ended before tracing started (%v); its log is %s", err, log.Name())
	case <-ctx.Done():
		recording.Stop()
		return nil, ctx.Err()
	case <-time.After(45 * time.Second):
		recording.Stop()
		return nil, fmt.Errorf("perfetto did not start tracing in 45 s; its log is %s", log.Name())
	}
	if sources.GPUState {
		address, ok := nvidiaGPU("/sys/class/drm", renderNode)
		if !ok {
			return recording, nil
		}
		// The sampler outlives ctx like the recording, until Stop.
		sampler, err := startGPUSampler(context.WithoutCancel(ctx), address)
		if err != nil {
			recording.Stop()
			return nil, err
		}
		recording.gpu = sampler
	}
	return recording, nil
}

// Stop ends the recording, waits for its file to be complete, and finishes
// it: the intervals the session marked become slices at their own times,
// and the GPU's samples become counter tracks.
func (recording *Recording) Stop() error {
	var samples []gpuSample
	var label string
	var sampled error
	if recording.gpu != nil {
		samples, sampled = recording.gpu.stop()
		label = recording.gpu.label
	}
	if err := recording.command.Process.Signal(syscall.SIGTERM); err != nil && !errors.Is(err, os.ErrProcessDone) {
		return err
	}
	select {
	case <-recording.done:
	case <-time.After(60 * time.Second):
		_ = recording.command.Process.Kill()
		<-recording.done
		return fmt.Errorf("perfetto did not finish %s in 60 s", recording.Path)
	}
	if err := finish(recording.Path, samples, label); err != nil {
		return fmt.Errorf("finish %s: %w", recording.Path, err)
	}
	if sampled != nil {
		return fmt.Errorf("sample the GPU's clocks: %w", sampled)
	}
	return nil
}
