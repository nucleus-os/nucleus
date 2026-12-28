package systrace

import (
	"bufio"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

// gpuSamplePeriod is how often a trace samples its GPU's state. NVIDIA
// moves its clocks over tens of milliseconds, and polling faster than this
// would itself keep the GPU from settling idle, the state a trace most
// needs to see.
const gpuSamplePeriod = 20 * time.Millisecond

// gpuCounter is one quantity a trace samples from its GPU: the nvidia-smi
// query field that reads it, and its counter track's name and unit.
type gpuCounter struct {
	field string
	name  string
	unit  string
}

// gpuCounters say whether a slow stretch of GPU work ran at low clocks:
// the graphics and memory clocks, the performance state (P0 fastest, P8
// idle), utilization, power, temperature, the reasons the driver is
// holding its clocks down, and the PCIe generation the link runs at.
var gpuCounters = []gpuCounter{
	{"clocks.gr", "graphics clock", "MHz"},
	{"clocks.mem", "memory clock", "MHz"},
	{"pstate", "performance state", "P"},
	{"utilization.gpu", "GPU utilization", "%"},
	{"utilization.memory", "memory utilization", "%"},
	{"power.draw.instant", "power", "W"},
	{"temperature.gpu", "temperature", "°C"},
	{"clocks_event_reasons.active", "clock event reasons", "mask"},
	{"pcie.link.gen.current", "PCIe link generation", "gen"},
}

// gpuSample is one reading of every counter, at its wall-clock time.
type gpuSample struct {
	at     time.Time
	values []float64
}

// gpuSampler records an NVIDIA GPU's counters while a trace records, with
// nvidia-smi, the driver's own tool. It queries only the GPU it names,
// though the driver's management library still opens every GPU's device
// to enumerate them; nothing runs on any GPU.
type gpuSampler struct {
	label   string
	command *exec.Cmd
	done    chan struct{}
	mutex   sync.Mutex
	samples []gpuSample
	failure error
}

// nvidiaGPU names the PCI device of renderNode's GPU when the NVIDIA driver
// drives it, or of the GPU that drives the console when renderNode is
// empty; ok is false for any other GPU. drm is the sysfs DRM class
// directory, /sys/class/drm.
func nvidiaGPU(drm, renderNode string) (address string, ok bool) {
	nodes := []string{filepath.Join(drm, filepath.Base(renderNode))}
	if renderNode == "" {
		nodes, _ = filepath.Glob(filepath.Join(drm, "renderD*"))
	}
	for _, node := range nodes {
		device, err := filepath.EvalSymlinks(filepath.Join(node, "device"))
		if err != nil {
			continue
		}
		if renderNode == "" {
			boot, _ := os.ReadFile(filepath.Join(device, "boot_vga"))
			if strings.TrimSpace(string(boot)) != "1" {
				continue
			}
		}
		driver, err := filepath.EvalSymlinks(filepath.Join(device, "driver"))
		if err != nil || filepath.Base(driver) != "nvidia" {
			return "", false
		}
		return filepath.Base(device), true
	}
	return "", false
}

// startGPUSampler samples the GPU at the PCI address, such as 0000:03:00.0,
// until stop.
func startGPUSampler(ctx context.Context, address string) (*gpuSampler, error) {
	tool, err := exec.LookPath("nvidia-smi")
	if err != nil {
		return nil, fmt.Errorf("the GPU at %s is NVIDIA's, and sampling its clocks needs nvidia-smi: %w", address, err)
	}
	fields := []string{"timestamp"}
	for _, counter := range gpuCounters {
		fields = append(fields, counter.field)
	}
	// nvidia-smi names a GPU by an eight-digit PCI domain.
	command := exec.CommandContext(ctx, tool, "-i", "0000"+address,
		"--query-gpu="+strings.Join(fields, ","), "--format=csv,noheader,nounits",
		"-lms", strconv.Itoa(int(gpuSamplePeriod/time.Millisecond)))
	output, err := command.StdoutPipe()
	if err != nil {
		return nil, err
	}
	if err := command.Start(); err != nil {
		return nil, fmt.Errorf("start nvidia-smi: %w", err)
	}
	sampler := &gpuSampler{label: "GPU " + strings.TrimPrefix(address, "0000:"), command: command, done: make(chan struct{})}
	go func() {
		defer close(sampler.done)
		lines := bufio.NewScanner(output)
		for lines.Scan() {
			sample, err := parseGPUSample(lines.Text())
			sampler.mutex.Lock()
			if err != nil {
				if sampler.failure == nil {
					sampler.failure = err
				}
			} else {
				sampler.samples = append(sampler.samples, sample)
			}
			sampler.mutex.Unlock()
		}
		if err := lines.Err(); err != nil {
			sampler.mutex.Lock()
			if sampler.failure == nil {
				sampler.failure = err
			}
			sampler.mutex.Unlock()
		}
	}()
	return sampler, nil
}

// parseGPUSample reads one line of the query: a local wall-clock timestamp
// with milliseconds, then each counter. A counter the GPU does not report
// reads as not a number.
func parseGPUSample(line string) (gpuSample, error) {
	parts := strings.Split(line, ",")
	if len(parts) != len(gpuCounters)+1 {
		return gpuSample{}, fmt.Errorf("nvidia-smi wrote %q, not %d fields", line, len(gpuCounters)+1)
	}
	at, err := time.ParseInLocation("2006/01/02 15:04:05.000", strings.TrimSpace(parts[0]), time.Local)
	if err != nil {
		return gpuSample{}, fmt.Errorf("nvidia-smi's timestamp %q: %w", parts[0], err)
	}
	sample := gpuSample{at: at, values: make([]float64, len(gpuCounters))}
	for index, part := range parts[1:] {
		text := strings.TrimSpace(part)
		var value float64
		switch {
		case strings.HasPrefix(text, "P"):
			value, err = strconv.ParseFloat(text[1:], 64)
		case strings.HasPrefix(text, "0x"):
			var mask uint64
			mask, err = strconv.ParseUint(text[2:], 16, 64)
			value = float64(mask)
		default:
			value, err = strconv.ParseFloat(text, 64)
		}
		if err != nil {
			value = nan
		}
		sample.values[index] = value
	}
	return sample, nil
}

// stop ends sampling and returns every sample taken.
func (sampler *gpuSampler) stop() ([]gpuSample, error) {
	_ = sampler.command.Process.Signal(os.Interrupt)
	select {
	case <-sampler.done:
	case <-time.After(5 * time.Second):
		_ = sampler.command.Process.Kill()
		<-sampler.done
	}
	_ = sampler.command.Wait()
	sampler.mutex.Lock()
	defer sampler.mutex.Unlock()
	if len(sampler.samples) == 0 && sampler.failure != nil {
		return nil, sampler.failure
	}
	return sampler.samples, nil
}
