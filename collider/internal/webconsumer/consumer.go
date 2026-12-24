// Package webconsumer builds and runs a browser application against the
// finished Web package, as a developer does with the Nucleus CLI.
package webconsumer

import (
	"bytes"
	"context"
	"fmt"
	"image/png"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/nucleusbuild"
	"github.com/nucleus-os/nucleus/collider/internal/nucleusrun"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdkfixture"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const fixture = "integration-tests/web-client"

// Consumer installs the finished package, which the task pkg assembles, from
// the commit of a repository that carries it, builds Counter with it, and
// requires its first frame in headless Chrome. No GPU is needed.
func Consumer(name, pkg string) task.Task {
	return task.Task{
		Name: name, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release",
		Recipe: identity.Module + "/internal/webconsumer", Needs: []string{pkg}, Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{fixture})
			if err != nil {
				return identity.Inputs{}, err
			}
			digest, err := env.Digest(pkg, "release")
			return identity.Inputs{Sources: sources, Consumed: map[string]string{"release": digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			finished, err := env.Fetch(ctx, pkg, "release")
			if err != nil {
				return nil, err
			}
			staged, err := sdkrepo.Stage(ctx, finished, filepath.Join(directory, "sdk"), filepath.Join(directory, "cache"))
			if err != nil {
				return nil, err
			}
			if len(staged.Installed) != 1 {
				return nil, fmt.Errorf("%s carries %d downloads for the Nucleus CLI, not one", pkg, len(staged.Installed))
			}
			project := filepath.Join(directory, "project")
			if err := os.CopyFS(project, os.DirFS(filepath.Join(env.Workspace, fixture))); err != nil {
				return nil, err
			}
			if err := selectStaged(ctx, project, staged); err != nil {
				return nil, err
			}
			site := filepath.Join(directory, "site")
			if _, err := nucleusbuild.BuildWeb(ctx, project, site, filepath.Join(staged.Directory, staged.Installed[0].Name)); err != nil {
				return nil, err
			}
			capture := filepath.Join(directory, "frame.png")
			// Exercise region replay in the capture and the ordinary canvas in the cursor probe.
			const wide = `document.querySelector("canvas").style.width = "2200px";`
			if err := nucleusrun.CheckWebInSoftware(ctx, site, capture, wide); err != nil {
				return nil, err
			}
			if err := drew(capture); err != nil {
				return nil, err
			}
			if err := nucleusrun.ProbeInSoftware(ctx, site, cursorProbe); err != nil {
				return nil, err
			}
			record := filepath.Join(directory, "record")
			return map[string]string{"record": record}, os.WriteFile(record, []byte("passed\n"), 0644)
		},
	}
}

// The browser sees only a canvas. Verify that the scene's actual hit test
// changes its CSS cursor, including the return to the default on exit.
const cursorProbe = `(async () => {
    const report = document.currentScript.dataset.report
    const main = document.querySelector("main")
    const canvas = document.querySelector("canvas")
    const frame = () => new Promise(resolve => requestAnimationFrame(resolve))
    try {
        while (main.hidden) await frame()
        for (const [type, x, y, expected] of [
            ["pointermove", 60, 60, "pointer"],
            ["pointermove", 60, 120, "text"],
            ["pointermove", 16, 16, "grab"],
            ["pointerleave", -1, -1, "default"],
        ]) {
            canvas.dispatchEvent(new PointerEvent(type, {
                pointerId: 1, pointerType: "mouse", clientX: x, clientY: y,
            }))
            // A pending frame can hold continuous input until its next turn.
            await frame()
            await frame()
            const actual = getComputedStyle(canvas).cursor
            if (actual !== expected) throw Error(type + " at " + x + "," + y +
                " expected " + expected + " cursor, got " + actual)
        }
        await fetch(report, { method: "POST", body: new Uint8Array(),
            headers: { "Content-Type": "application/octet-stream" } })
    } catch (error) {
        await fetch(report, { method: "POST", body: String(error) })
    }
})()`

// selectStaged leaves the project as SwiftPM does once it resolves the
// staged version: required, checked out, and named in the lockfile. The Web package
// alone has no manifest for SwiftPM to resolve, because no SwiftPM target is
// the browser's.
func selectStaged(ctx context.Context, project string, staged sdkrepo.Staged) error {
	repository := strings.TrimPrefix(staged.Mirror, "file://")
	checkout := filepath.Join(project, ".build", "checkouts", "nucleus-sdk")
	if out, err := exec.CommandContext(ctx, "git", "clone", "--quiet", "--branch", staged.Version, repository, checkout).CombinedOutput(); err != nil {
		return fmt.Errorf("check out the staged SDK: %w: %s", err, out)
	}
	commit, err := exec.CommandContext(ctx, "git", "-C", checkout, "rev-parse", "HEAD").Output()
	if err != nil {
		return err
	}
	return sdkfixture.Lock(project, staged.Version, string(bytes.TrimSpace(commit)))
}

// Counter paints two overlapping white fills at half opacity over black.
// Both regions must receive opacity once, after the draws are combined.
func drew(path string) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	frame, err := png.Decode(file)
	if err != nil {
		return err
	}
	if r, g, b, _ := frame.At(48, 16).RGBA(); r|g|b != 0 {
		return fmt.Errorf("Counter opacity probe needs a black background, got RGB (%d,%d,%d)", r>>8, g>>8, b>>8)
	}
	// The second overlapping fill crosses the clip between adjacent regions.
	for _, x := range []int{16, 32, 1900, 1919, 1920, 1927} {
		r, g, b, _ := frame.At(x, 16).RGBA()
		if r < 126*257 || r > 130*257 || g != r || b != r {
			return fmt.Errorf("Counter opacity at (%d,16): got RGB (%d,%d,%d), want half white over black", x, r>>8, g>>8, b>>8)
		}
	}
	return nil
}
