package androidsmoke

import (
	"context"
	"encoding/csv"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const traceConfig = `
duration_ms: 5000
buffers { size_kb: 32768 fill_policy: DISCARD }
data_sources { config { name: "linux.process_stats" process_stats_config { scan_all_processes_on_start: true } } }
data_sources { config { name: "android.surfaceflinger.frame" } }
data_sources { config { name: "android.surfaceflinger.frametimeline" } }
data_sources { config { name: "linux.ftrace" ftrace_config {
  atrace_apps: "` + app + `"
  atrace_categories: "gfx"
  atrace_categories: "view"
  ftrace_events: "sched/sched_switch"
  ftrace_events: "sched/sched_waking"
  ftrace_events: "power/cpu_frequency"
} } }
`

// Record the focused animation before any scrcpy or input activity.
// Stream over adb without allocating a named trace on the phone.
func (g guest) profile(ctx context.Context, pid string, pass int) error {
	dir, err := os.MkdirTemp(".nucleus", "android-profile-")
	if err != nil {
		return err
	}
	path := filepath.Join(dir, "animation.pftrace")
	file, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	cmd := exec.CommandContext(ctx, g.adb, "-s", g.serial, "shell", "-T", "perfetto", "--txt", "-c", "-", "-o", "-")
	cmd.Env = g.env
	cmd.Stdin = strings.NewReader(traceConfig)
	cmd.Stdout = file
	var diagnostics strings.Builder
	cmd.Stderr = &diagnostics
	err = cmd.Run()
	closeErr := file.Close()
	if err != nil {
		return fmt.Errorf("perfetto: %w: %s", err, diagnostics.String())
	}
	if closeErr != nil {
		return closeErr
	}
	fmt.Println("Android trace", path, "pid", pid, "pass", pass)
	id, err := strconv.Atoi(pid)
	if err != nil {
		return err
	}
	query := fmt.Sprintf(frameQuery, id)
	out, err := exec.CommandContext(ctx, "trace_processor", "--no-agent", "query", path, query).Output()
	if err != nil {
		if exit, ok := err.(*exec.ExitError); ok {
			return fmt.Errorf("trace_processor: %w: %s", err, exit.Stderr)
		}
		return err
	}
	fmt.Print(string(out))
	if err := os.WriteFile(filepath.Join(dir, "frames.csv"), out, 0600); err != nil {
		return err
	}
	return checkFrames(string(out))
}

func (g guest) profiling() bool {
	return !g.validation && !strings.HasPrefix(g.serial, "emulator-") && os.Getenv("NUCLEUS_TEST_ANDROID_PERFETTO") == "1"
}

func checkFrames(data string) error {
	rows, err := csv.NewReader(strings.NewReader(data)).ReadAll()
	if err != nil || len(rows) != 2 || len(rows[1]) != 15 {
		return fmt.Errorf("invalid frame report")
	}
	row := rows[1]
	for _, field := range row[:4] {
		if count, err := strconv.Atoi(field); err != nil || count < 120 {
			return fmt.Errorf("insufficient render, scheduler or SurfaceView evidence")
		}
	}
	if row[4] != "0" || row[0] != row[1] {
		return fmt.Errorf("incomplete trace")
	}
	ticks, _ := strconv.Atoi(row[0])
	if samples, err := strconv.Atoi(row[13]); err != nil || samples < ticks-2 || samples > ticks+2 {
		return fmt.Errorf("GPU timestamp coverage %s for %d ticks", row[13], ticks)
	}
	period, err := strconv.ParseFloat(row[10], 64)
	if err != nil || !(period > 0 && period < 100) {
		return fmt.Errorf("missing SurfaceFlinger vsync period")
	}
	if row[11] != "0" || row[12] != "0" {
		return fmt.Errorf("unstable vsync or missed presentations at %s ms: %s long vsync intervals, %s long display intervals", row[10], row[11], row[12])
	}
	return nil
}

// Restrict all populations to the intersection of app and display coverage.
// SurfaceFlinger's GPU slices measure queue to acquire fence, including
// queue wait. Only Graphite's counter measures Vulkan timestamp intervals.
const frameQuery = `WITH ticks AS (
 SELECT s.ts,s.dur,th.utid FROM slice s JOIN thread_track t ON s.track_id=t.id
 JOIN thread th USING(utid) JOIN process p USING(upid)
 WHERE p.pid=%d AND th.name='Nucleus Render' AND s.name='Nucleus.render' AND s.dur>0
), frames AS (
 SELECT s.ts,s.dur,t.name FROM slice s JOIN track t ON t.id=s.track_id
 WHERE t.type='graphics_frame_event' AND instr(t.name,'SurfaceView[dev.nucleus.android.smoke/')>0
 AND s.dur>0
), running AS (
 SELECT ts,dur,utid FROM sched WHERE utid IN (SELECT utid FROM ticks) AND dur>0
), bounds AS (
 SELECT max((SELECT min(ts) FROM ticks),(SELECT min(ts) FROM running),min(ts)) AS lo,
        min((SELECT max(ts+dur) FROM ticks),(SELECT max(ts+dur) FROM running),max(ts+dur)) AS hi
 FROM frames WHERE name GLOB 'Display_*'
), render AS (
 SELECT r.*,(SELECT sum(min(c.ts+c.dur,r.ts+r.dur)-max(c.ts,r.ts))
 FROM running c WHERE c.utid=r.utid AND c.ts<r.ts+r.dur AND c.ts+c.dur>r.ts) AS cpu
 FROM ticks r,bounds WHERE ts>=lo AND ts+dur<=hi
), vsync AS (
 SELECT c.ts-lag(c.ts) OVER (ORDER BY c.ts) AS delta
 FROM counter c JOIN counter_track t ON t.id=c.track_id,bounds
 WHERE t.name='VSYNC-sf' AND c.ts BETWEEN lo AND hi
), cadence AS (
 SELECT percentile(delta,50) AS period FROM vsync HAVING count(delta)>=120
), timestamps AS (
 SELECT c.value FROM counter c JOIN process_counter_track t ON t.id=c.track_id
 JOIN process p USING(upid),bounds WHERE p.pid=%[1]d AND t.name='Nucleus.gpu_ns'
 AND c.ts BETWEEN lo AND hi AND c.value>0
), phases AS (
 SELECT substr(name,1,3) AS kind,dur FROM frames,bounds WHERE ts>=lo AND ts+dur<=hi
)
SELECT count(*) AS ticks,count(cpu) AS scheduled,
 (SELECT count(*) FROM phases WHERE kind='GPU') AS fences,
 (SELECT count(*) FROM phases WHERE kind='Dis') AS intervals,
 (SELECT count(*) FROM stats WHERE severity='data_loss' AND value>0) AS losses,
 round(percentile(cpu,95)/1e6,3) AS cpu_p95_ms,
 round(percentile(dur,95)/1e6,3) AS wall_p95_ms,
 (SELECT round(percentile(dur,95)/1e6,3) FROM phases WHERE kind='GPU') AS fence_p95_ms,
 (SELECT round(percentile(dur,50)/1e6,3) FROM phases WHERE kind='Dis') AS display_median_ms,
 (SELECT round(max(dur)/1e6,3) FROM phases WHERE kind='Dis') AS display_max_ms,
 (SELECT round(period/1e6,3) FROM cadence) AS vsync_ms,
 (SELECT count(*) FROM vsync,cadence WHERE delta>1.5*period) AS vsync_gaps,
 (SELECT count(*) FROM phases,cadence WHERE kind='Dis' AND dur>1.5*period) AS display_gaps,
 (SELECT count(*) FROM timestamps) AS gpu_samples,
 (SELECT round(percentile(value,95)/1e6,3) FROM timestamps) AS gpu_p95_ms
FROM render`

// Activity pause precedes the system's transition to a background process.
// Only ask for background pressure after ActivityManager confirms it.
func (g guest) trimBackground(ctx context.Context, pid string) error {
	packages, err := g.run(ctx, "shell", "pm", "list", "packages", "-U", app)
	if err != nil {
		return err
	}
	match := regexp.MustCompile(`^package:` + regexp.QuoteMeta(app) + ` uid:(\d+)$`).FindStringSubmatch(packages)
	if match == nil {
		return fmt.Errorf("missing smoke UID")
	}
	wait, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	for {
		state, err := g.run(wait, "shell", "am", "get-uid-state", match[1])
		if err != nil {
			return err
		}
		if strings.Contains(state, "(LAST_ACTIVITY)") || strings.Contains(state, "(CACHED_") {
			break
		}
		select {
		case <-wait.Done():
			return fmt.Errorf("smoke process did not enter background: %s", state)
		case <-time.After(200 * time.Millisecond):
		}
	}
	if _, err := g.run(ctx, "shell", "am", "send-trim-memory", app, "BACKGROUND"); err != nil {
		return err
	}
	return g.await(ctx, pid, "(?s)pause-after-stop .*trim level=40 resumed=false replacements=0")
}

func (g guest) checkStatic(ctx context.Context, pid string, launch []string) error {
	if _, err := g.run(ctx, append(launch, "--activity-single-top", "--ez", "landscape", "true")...); err != nil {
		return err
	}
	if err := g.awaitLog(ctx, pid, "landscape buffer", func(logs string) bool {
		view := viewGeometry(logs, 1)
		return view.width > view.height && strings.Contains(logs, fmt.Sprintf("buffer=%dx%d/", view.width, view.height))
	}); err != nil {
		return err
	}
	if _, err := g.run(ctx, append(launch, "--activity-single-top", "--ez", "replace", "true", "--ez", "idle", "true")...); err != nil {
		return err
	}
	return g.awaitLog(ctx, pid, "static surface to stop requesting frames", idleSurface)
}

var staticLine = regexp.MustCompile(`periodic replacements=2 .*?frames=(\d+).*attempts=(\d+),matched=\w+,posted=([1-9]\d*),failures=0,`)

func idleSurface(logs string) bool {
	lines := staticLine.FindAllStringSubmatch(logs, -1)
	if len(lines) < 3 {
		return false
	}
	last := lines[len(lines)-1]
	for _, line := range lines[len(lines)-3:] {
		if line[1] != last[1] || line[2] != last[2] || line[3] != last[3] {
			return false
		}
	}
	return true
}
