package layoutbench

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/layoutbench/reference"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const train = "train"

// policies are the compiler policies compared with the release build, each
// adding one thing to the one it starts from.
//
// The driver silently drops the -ir-profile flags unless each goes to the
// frontend.
func policies(release framework.Configuration, profile string) []framework.Configuration {
	step := func(base framework.Configuration, name string, change func(*framework.Configuration)) framework.Configuration {
		c := base
		c.Name = "layout-" + name
		c.Swift, c.Link = slices.Clone(base.Swift), slices.Clone(base.Link)
		change(&c)
		return c
	}
	deploy := step(release, "deploy", func(c *framework.Configuration) { c.DisableTesting = true })
	cross := step(deploy, "cross", func(c *framework.Configuration) {
		c.Bundled = true
		c.Swift = append(c.Swift, "-cross-module-optimization")
	})
	static := step(cross, "static", func(c *framework.Configuration) { c.Static = true })
	// The compile names the static libraries its objects autolink.
	runtime := step(static, "runtime", func(c *framework.Configuration) { c.Swift = append(c.Swift, "-static-stdlib") })
	thin := step(runtime, "runtime-thin", func(c *framework.Configuration) { c.LTO = "llvm-thin" })
	full := step(runtime, "runtime-full", func(c *framework.Configuration) { c.LTO = "llvm-full" })
	guided := step(runtime, "runtime-guided", func(c *framework.Configuration) { c.Profile = profile })
	return []framework.Configuration{deploy, cross, static, runtime, thin, full, guided}
}

// Static is the policy a deployed program takes: one image that holds the
// Swift runtime, optimized across its modules.
func Static(release framework.Configuration) framework.Configuration {
	all := policies(release, "")
	return all[slices.IndexFunc(all, func(c framework.Configuration) bool { return c.Name == "layout-runtime" })]
}

// trainTasks record the profile that guides optimization. It comes from the
// native view workloads, so no trace the policies are ranked on trains them.
func trainTasks(build framework.Build, name string) []task.Task {
	c := &build.Configuration
	c.Name, c.DisableTesting, c.Bundled, c.Static = "layout-train", true, true, true
	c.Swift = append(slices.Clone(c.Swift), "-cross-module-optimization", "-static-stdlib", "-Xfrontend", "-ir-profile-generate")
	c.Link = []string{"-profile-generate"}
	driver := runner{"Retained", build.ProductTask(nativeViews), "bin/" + nativeViews, nil}
	return append(build.Tasks([]string{nativeViews}), runTask(task.Task{
		Name: name, Role: build.Role, Configuration: c.Name, Group: "benchmark",
		Recipe: identity.Module + "/internal/layoutbench", Needs: []string{driver.producer}, Tools: build.RequiredTools(),
		Outputs: []string{"profile"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			inputs := identity.Inputs{Consumed: map[string]string{}}
			return inputs, framework.Consume(env, inputs.Consumed, "tree", driver.producer)
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			run, err := executor(ctx, env, dir, name, build, []string{driver.producer}, "", false)
			if err != nil {
				return nil, err
			}
			input := filepath.Join(dir, "input")
			profile := filepath.Join(dir, "profdata")
			merge := []string{"merge", "-o", profile}
			for _, f := range viewWorkloads() {
				var data bytes.Buffer
				if err := f.write(&data, f.trace(6, 24)); err != nil {
					return nil, err
				}
				if err := os.WriteFile(input, data.Bytes(), 0644); err != nil {
					return nil, err
				}
				output := filepath.Join(dir, f.name)
				if err := run(f.name, f, driver, train, input, output); err != nil {
					return nil, err
				}
				merge = append(merge, output+".profraw")
			}
			chain, err := runEnvironment(ctx, build, env, dir)
			if err != nil {
				return nil, err
			}
			command := process.Command{Path: filepath.Join(filepath.Dir(chain.Swiftc), "llvm-profdata"), Args: merge,
				Dir: dir, Env: chain.Variables, Isolated: chain.Isolated, Root: chain.Root}
			return map[string]string{"profile": profile}, env.Execute(ctx, []task.Action{{Name: name + ".merge", Command: command}})
		},
	}))
}

// desktop are the programs a policy must also build, and the benchmarks
// that measure the libraries they share. No lane runs them here.
var desktop = []string{"NucleusCompositor", "NucleusShell", "HeadlessBenchmarks", "LinuxBenchmarks"}

const wayland = "WaylandBenchmarks"

// PolicyTasks run one driver built under each compiler policy beside the
// references, whose products Tasks declares. Only the compiler flags of
// first-party Swift differ between the retained runners.
func PolicyTasks(build framework.Build) []task.Task {
	shaping := reference.Shaping(build.Role).Name
	runners := []runner{{"Retained", build.ProductTask(swift), "bin/" + swift, nil}}
	needs := []string{shaping, build.ProductTask(swift)}
	for _, unit := range build.RuntimeLibraries([]string{swift}) {
		needs = append(needs, build.LinkTask(unit))
	}
	profile := "layout-train." + build.Role
	tasks := trainTasks(build, profile)
	for _, configuration := range policies(build.Configuration, profile) {
		variant := build
		variant.Configuration = configuration
		roots := []string{swift}
		if build.Role == role.Linux {
			roots = append(roots, desktop...)
		}
		tasks = append(tasks, variant.Tasks(roots)...)
		if configuration.Name == "layout-runtime" && build.Role == role.Linux {
			// The Wayland benchmarks reach into the compositor's runtime.
			testable := variant
			testable.Configuration.Name, testable.Configuration.DisableTesting = "layout-testable", false
			tasks = append(tasks, testable.Tasks([]string{wayland})...)
		}
		product := variant.ProductTask(swift)
		needs = append(needs, product)
		for _, unit := range variant.RuntimeLibraries([]string{swift}) {
			needs = append(needs, variant.LinkTask(unit))
		}
		name := "Retained-" + configuration.Name[len("layout-"):]
		runners = append(runners, runner{name, product, "bin/" + swift, nil})
	}
	for _, engine := range []string{"taffy", "starlight", "yoga"} {
		product := reference.Product(build.Role, engine).Name
		needs = append(needs, product)
		runners = append(runners, runner{engine, product, engine, nil})
	}
	name := "benchmark.layout-policy." + build.Role
	return append(tasks, runTask(task.Task{
		Name: name, Role: build.Role, Configuration: build.Configuration.Name, Group: "benchmark", Measures: true,
		Recipe: identity.Module + "/internal/layoutbench", Needs: needs, Tools: build.RequiredTools(),
		Outputs: []string{"summary", "samples"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			inputs := identity.Inputs{Consumed: map[string]string{}, Arguments: []string{os.Getenv("NUCLEUS_LAYOUT_RUN")}}
			return inputs, framework.Consume(env, inputs.Consumed, "tree", needs...)
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			run, err := executor(ctx, env, dir, name, build, needs, shaping, false)
			if err != nil {
				return nil, err
			}
			files, err := measure(dir, build.Role, runners, workloads(), []string{"verify", "measure"}, false, run)
			delete(files, "memory")
			return files, err
		},
	}))
}
