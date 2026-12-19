package layoutbench

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/chromium"
	"github.com/nucleus-os/nucleus/collider/internal/headless"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/layoutbench/reference"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/supervise"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const browserName = "layout-reference.chromium." + role.Linux
const script = "integration-tests/layout/browser/geometry.js"

// The shared integer expectations must agree with CSS before they can
// qualify native timings. This task is independent of the run label.
func browserTask() task.Task {
	return linuxroot.BrowserRun.Reads(task.Task{
		Name: browserName, Role: role.Linux, Configuration: "release", Group: "tests",
		Recipe: identity.Module + "/internal/layoutbench", Outputs: []string{"geometry"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{script})
			return identity.Inputs{Sources: sources, Arguments: []string{chromium.Version, chromium.Digest, reference.FontDigest}}, err
		},
		Run: checkCSS,
	})
}

func checkCSS(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
	js, err := os.ReadFile(filepath.Join(env.Workspace, script))
	if err != nil {
		return nil, err
	}
	traces := map[string]string{}
	for _, f := range workloads() {
		var trace strings.Builder
		if err := f.write(&trace, f.trace(0, 2)); err != nil {
			return nil, err
		}
		traces[f.name] = trace.String()
	}
	font, err := acquire.Fetch(ctx, reference.FontURL, reference.FontDigest)
	if err != nil {
		return nil, err
	}
	defer font.Release()
	raw, err := os.ReadFile(font.Path)
	if err != nil {
		return nil, err
	}
	data, err := json.Marshal(map[string]any{"traces": traces, "labels": labels, "font": base64.StdEncoding.EncodeToString(raw)})
	if err != nil {
		return nil, err
	}
	document := `<!doctype html><meta charset=utf-8><style>
body { margin: 0; direction: ltr; font: 16px/1 monospace }
div { display: flex; flex: 0 0 auto; box-sizing: border-box; min-width: 0; min-height: 0;
      align-items: flex-start; align-content: flex-start; justify-content: flex-start }
</style><body><script>const {traces, labels, font} = ` + string(data) + ";\n" + string(js) + "</script>"
	command, err := headless.Page(ctx, env, dir, document, "60000")
	if err != nil {
		return nil, err
	}
	var dom bytes.Buffer
	run := func(ctx context.Context, log io.Writer) error {
		ctx, cancel := context.WithTimeout(ctx, time.Minute)
		defer cancel()
		runner := supervise.Runner{Grace: time.Second}
		_, err := runner.Run(ctx, command, io.MultiWriter(log, &dom))
		return err
	}
	if err := env.Execute(ctx, []task.Action{{Name: browserName + ".replay", Class: task.Test, Func: run}}); err != nil {
		return nil, err
	}
	body, err := headless.Result(dom.Bytes())
	if err != nil {
		return nil, err
	}
	var result struct {
		Geometry map[string]string
		Advances []float64
		Widths   []int
	}
	if err := json.Unmarshal(body, &result); err != nil {
		return nil, err
	}
	if !slices.Equal(result.Widths, advances) {
		return nil, fmt.Errorf("Chromium shaped widths %v (%v), want %v", result.Widths, result.Advances, advances)
	}
	geometry := result.Geometry
	if len(geometry) != len(traces) {
		return nil, fmt.Errorf("Chromium returned %d of %d fixtures", len(geometry), len(traces))
	}
	for _, f := range workloads() {
		if err := f.verify(strings.NewReader(geometry[f.name]), f.trace(0, 2)); err != nil {
			return nil, fmt.Errorf("Chromium %s: %w", f.name, err)
		}
	}
	path := filepath.Join(dir, "geometry.json")
	return map[string]string{"geometry": path}, os.WriteFile(path, body, 0644)
}
