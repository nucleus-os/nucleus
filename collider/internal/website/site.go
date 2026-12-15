// Package website assembles static browser directories from the linked
// application and the exact runtime and fixture assets that it uses.
package website

import (
	"context"
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/webkitbindings"
	"github.com/nucleus-os/nucleus/collider/internal/webruntime"
)

const trial = "platforms/web/trial"

var Names = []string{"showcase", "land", "orbit", "pelagia", "notes"}

func Name(app string) string { return "web.site." + app }

func Task(app string) task.Task {
	link := "web.app." + app
	needs := []string{link, webruntime.Name}
	script := "host.js"
	runtime := []string{"canvas.js", "graphite.js"}
	fixtures := []string{"gpu.js"}
	switch app {
	case "orbit", "pelagia", "notes":
		script = "orbit.js"
		needs = append(needs, webkitbindings.Name)
		runtime = append(runtime, "application.js")
		if app == "notes" {
			runtime = append(runtime, "document.js", "services.js")
			fixtures = append(fixtures, "notebook.js", "survey.txt")
		}
	case "land", "showcase":
	default:
		panic("unknown browser application " + app)
	}
	fixtures = append(fixtures, script)
	files := map[string][]string{link: {app + ".mjs", app + ".wasm"}, webruntime.Name: runtime}
	if script == "orbit.js" {
		files[webkitbindings.Name] = []string{"runtime.mjs"}
	}
	return task.Task{Name: Name(app), Role: role.Linux, Target: "browser", Configuration: "release",
		Recipe: identity.Module + "/internal/website", Needs: needs, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			paths := []string{trial + "/" + app + ".html"}
			for _, file := range fixtures {
				paths = append(paths, trial+"/"+file)
			}
			sources, err := identity.GitSources(ctx, env.Workspace, paths)
			if err != nil {
				return identity.Inputs{}, err
			}
			if len(sources) != len(paths) {
				return identity.Inputs{}, fmt.Errorf("missing static inputs for %s", app)
			}
			in := identity.Inputs{Sources: sources, Consumed: map[string]string{}}
			for _, dep := range needs {
				digest, err := env.Digest(dep, "tree")
				if err != nil {
					return in, err
				}
				in.Consumed[dep+":tree"] = digest
			}
			return in, nil
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			root := filepath.Join(env.Workspace, trial)
			var assets []string
			for _, file := range fixtures {
				assets = append(assets, filepath.Join(root, file))
			}
			for _, dep := range needs {
				tree, err := env.Tree(ctx, dep)
				if err != nil {
					return nil, err
				}
				for _, file := range files[dep] {
					assets = append(assets, filepath.Join(tree, file))
				}
			}
			index, err := os.ReadFile(filepath.Join(root, app+".html"))
			if err != nil {
				return nil, err
			}
			if err = assemble(dir+"/site", string(index), script, assets); err != nil {
				return nil, err
			}
			out := dir + "/site.tar"
			return map[string]string{"tree": out}, archive.Write(dir+"/site", out)
		}}
}

// Hash executable assets, including names, in declaration order. Relative
// module imports stay inside that generation, even under a URL prefix.
func assemble(root, index, script string, assets []string) error {
	stage := root + "/assets"
	if err := os.MkdirAll(stage, 0755); err != nil {
		return err
	}
	hash := sha256.New()
	for _, path := range assets {
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if len(data) == 0 {
			return fmt.Errorf("empty site asset %s", path)
		}
		name := filepath.Base(path)
		// The native notebook client also imports this public data URL.
		if name == "survey.txt" {
			if err := os.WriteFile(root+"/"+name, data, 0644); err != nil {
				return err
			}
			continue
		}
		fmt.Fprintf(hash, "%s\x00%x\n", name, sha256.Sum256(data))
		if err = os.WriteFile(stage+"/"+name, data, 0644); err != nil {
			return err
		}
	}
	generation := fmt.Sprintf("assets-%x", hash.Sum(nil))
	if err := os.Rename(stage, root+"/"+generation); err != nil {
		return err
	}
	entry := `src="./` + script + `"`
	if strings.Count(index, entry) != 1 {
		return fmt.Errorf("expected one %s entry", script)
	}
	index = strings.Replace(index, entry, `src="./`+generation+"/"+script+`"`, 1)
	return os.WriteFile(root+"/index.html", []byte(index), 0644)
}
