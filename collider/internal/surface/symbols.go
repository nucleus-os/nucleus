package surface

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// ModulesFile lists the documented modules of a platform's symbols, each
// with the documented modules it imports.
const ModulesFile = "modules.json"

// Symbols extracts what a platform's SDK documents: the symbol graph, with
// its doc comments, of every module the products re-export, read from the
// public interface a client compiles against. A facade only repeats what it
// re-exports, without the comments, so the modules that define the
// declarations are documented in its place. A module's articles, in its
// <Module>.docc catalog, come along. Its output is a tar of a directory for
// each module and ModulesFile.
func Symbols(build framework.Build) task.Task {
	modules, needs := public(build)
	facades := sdk.Products(build.Graph, build.Platform())
	name := taskName("sdk.symbols.", build)
	catalogs := func(ctx context.Context, env *task.Env) (map[string][]identity.Source, []identity.Source, error) {
		held := map[string][]identity.Source{}
		var every []identity.Source
		for _, module := range modules {
			found, err := identity.GitSources(ctx, env.Workspace, []string{catalog(build.Graph, module)})
			if err != nil {
				return nil, nil, err
			}
			held[module], every = found, append(every, found...)
		}
		return held, every, nil
	}
	symbols := task.Task{
		Name: name, Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Needs: needs, Recipe: identity.Module + "/internal/surface", Outputs: []string{"symbols"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			// The comments are beside the binary module.
			for _, slot := range []string{"interface", "module"} {
				if err := framework.Consume(env, consumed, slot, needs...); err != nil {
					return identity.Inputs{}, err
				}
			}
			_, articles, err := catalogs(ctx, env)
			if err != nil {
				return identity.Inputs{}, err
			}
			tools, err := systemTools(env, build)
			return identity.Inputs{Arguments: append([]string{"facades"}, append(slices.Clone(facades), modules...)...), Sources: articles, Consumed: consumed, Tools: tools}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			interfaces, err := stageInterfaces(ctx, env, modules, needs, directory)
			if err != nil {
				return nil, err
			}
			for i, module := range modules {
				if err := stage(ctx, env, needs[i], "module", module+".swiftdoc", filepath.Join(directory, module+"-module"), interfaces); err != nil {
					return nil, err
				}
			}
			documented, err := documented(interfaces, facades, modules)
			if err != nil {
				return nil, err
			}
			extractor, target, err := swiftTool(ctx, env, build, directory, "swift-symbolgraph-extract")
			if err != nil {
				return nil, err
			}
			articles, _, err := catalogs(ctx, env)
			if err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "symbols")
			var actions []task.Action
			for _, module := range slices.Sorted(maps.Keys(documented)) {
				graphs := filepath.Join(output, module)
				if err := os.MkdirAll(graphs, 0755); err != nil {
					return nil, err
				}
				for _, article := range articles[module] {
					relative, err := filepath.Rel(filepath.Dir(catalog(build.Graph, module)), article.Path)
					if err != nil {
						return nil, err
					}
					if err := os.MkdirAll(filepath.Dir(filepath.Join(graphs, relative)), 0755); err != nil {
						return nil, err
					}
					if err := sdk.CopyFile(filepath.Join(env.Workspace, article.Path), filepath.Join(graphs, relative)); err != nil {
						return nil, err
					}
				}
				command := extractor
				command.Args = append(slices.Clone(target), "-module-name", module, "-I", interfaces, "-minimum-access-level", "public",
					"-module-cache-path", filepath.Join(directory, "cache"), "-output-dir", graphs)
				actions = append(actions, task.Action{Name: name + "." + module, Command: command})
			}
			actions = append(actions, task.Action{Name: name + ".coverage", After: names(actions), Func: func(_ context.Context, log io.Writer) error {
				if err := settle(output); err != nil {
					return err
				}
				return report(output, slices.Sorted(maps.Keys(documented)), log)
			}})
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			data, err := json.MarshalIndent(documented, "", "  ")
			if err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(output, ModulesFile), append(data, '\n'), 0644); err != nil {
				return nil, err
			}
			return map[string]string{"symbols": output + ".tar"}, archive.Write(output, output+".tar")
		},
	}
	if build.Role == role.Linux {
		return linuxroot.Compile.Reads(symbols)
	}
	symbols.Tools = build.RequiredTools()
	return symbols
}

// settle rewrites every symbol graph under directory with its symbols and
// relationships in one order. Both are sets, and the extractor writes a set
// in an order that differs between two runs over the same interface.
func settle(directory string) error {
	graphs, err := filepath.Glob(filepath.Join(directory, "*", "*.symbols.json"))
	if err != nil {
		return err
	}
	for _, path := range graphs {
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if data, err = ordered(data); err != nil {
			return fmt.Errorf("read symbol graph %s: %w", filepath.Base(path), err)
		}
		if err := os.WriteFile(path, data, 0644); err != nil {
			return err
		}
	}
	return nil
}

// ordered is a symbol graph with its sets sorted by their members' text.
func ordered(data []byte) ([]byte, error) {
	var graph map[string]json.RawMessage
	if err := json.Unmarshal(data, &graph); err != nil {
		return nil, err
	}
	for _, name := range []string{"symbols", "relationships"} {
		var members []json.RawMessage
		if err := json.Unmarshal(graph[name], &members); err != nil {
			return nil, fmt.Errorf("%s: %w", name, err)
		}
		slices.SortFunc(members, func(a, b json.RawMessage) int { return bytes.Compare(a, b) })
		sorted, err := encode(members)
		if err != nil {
			return nil, err
		}
		graph[name] = sorted
	}
	return encode(graph)
}

// encode writes a value without escaping what only HTML reserves, which
// declarations are full of.
func encode(value any) ([]byte, error) {
	var data bytes.Buffer
	encoder := json.NewEncoder(&data)
	encoder.SetEscapeHTML(false)
	err := encoder.Encode(value)
	return data.Bytes(), err
}

// catalog is where a module keeps its articles.
func catalog(graph framework.Graph, module string) string {
	return filepath.Join(graph.Module(module).Path, module+".docc")
}

func names(actions []task.Action) []string {
	var listed []string
	for _, action := range actions {
		listed = append(listed, action.Name)
	}
	return listed
}

// documented returns the modules the facades reach through re-exports, each
// with the others it imports. The facades themselves are left out.
func documented(interfaces string, facades, modules []string) (map[string][]string, error) {
	imported := map[string][]string{}
	reached := map[string]bool{}
	pending := slices.Clone(facades)
	for len(pending) > 0 {
		module := pending[len(pending)-1]
		pending = pending[:len(pending)-1]
		if _, read := imported[module]; read || !slices.Contains(modules, module) {
			continue
		}
		data, err := os.ReadFile(filepath.Join(interfaces, module+".swiftinterface"))
		if err != nil {
			return nil, err
		}
		reads, reexports := imports(string(data))
		imported[module] = reads
		for _, exported := range reexports {
			reached[exported] = true
			pending = append(pending, exported)
		}
	}
	result := map[string][]string{}
	for module := range reached {
		if slices.Contains(facades, module) || !slices.Contains(modules, module) {
			continue
		}
		result[module] = []string{}
	}
	for module := range result {
		for _, other := range imported[module] {
			if _, known := result[other]; known && other != module && !slices.Contains(result[module], other) {
				result[module] = append(result[module], other)
			}
		}
		slices.Sort(result[module])
	}
	if len(result) == 0 {
		return nil, fmt.Errorf("the products %s re-export no module", strings.Join(facades, ", "))
	}
	return result, nil
}

// imports lists the modules a textual interface imports, and those of them
// it re-exports.
func imports(source string) (all, reexported []string) {
	lines := bufio.NewScanner(strings.NewReader(source))
	lines.Buffer(nil, 1<<24)
	for lines.Scan() {
		words := strings.Fields(lines.Text())
		exported := false
		for len(words) > 0 && (strings.HasPrefix(words[0], "@") || words[0] == "public") {
			exported = exported || words[0] == "@_exported"
			words = words[1:]
		}
		if len(words) < 2 || words[0] != "import" {
			continue
		}
		all = append(all, words[1])
		if exported {
			reexported = append(reexported, words[1])
		}
	}
	return all, reexported
}

// coverage counts public declarations and those with a doc comment. It is
// reported with every extraction and never fails one.
type coverage struct{ documented, total int }

func (value coverage) String() string {
	percent := 100
	if value.total > 0 {
		percent = value.documented * 100 / value.total
	}
	return fmt.Sprintf("%d/%d documented public symbols, %d%%", value.documented, value.total, percent)
}

// report logs each module's documentation coverage, and fails when a module
// has no graph.
func report(symbols string, modules []string, log io.Writer) error {
	var totals coverage
	for _, module := range modules {
		var counted coverage
		graphs, err := filepath.Glob(filepath.Join(symbols, module, "*.symbols.json"))
		if err != nil {
			return err
		}
		if !slices.Contains(graphs, filepath.Join(symbols, module, module+".symbols.json")) {
			return fmt.Errorf("the extractor wrote no symbol graph for %s", module)
		}
		for _, graph := range graphs {
			data, err := os.ReadFile(graph)
			if err != nil {
				return err
			}
			found, err := count(data)
			if err != nil {
				return fmt.Errorf("read symbol graph %s: %w", filepath.Base(graph), err)
			}
			counted.documented += found.documented
			counted.total += found.total
		}
		fmt.Fprintf(log, "  %s  %s\n", module, counted)
		totals.documented += counted.documented
		totals.total += counted.total
	}
	fmt.Fprintf(log, "  all modules  %s\n", totals)
	return nil
}

// count leaves out members the compiler synthesizes, which have no source
// to document.
func count(data []byte) (coverage, error) {
	var graph struct {
		Symbols []struct {
			AccessLevel string `json:"accessLevel"`
			Identifier  struct {
				Precise string `json:"precise"`
			} `json:"identifier"`
			DocComment json.RawMessage `json:"docComment"`
		} `json:"symbols"`
	}
	if err := json.Unmarshal(data, &graph); err != nil {
		return coverage{}, err
	}
	var result coverage
	for _, symbol := range graph.Symbols {
		if (symbol.AccessLevel != "public" && symbol.AccessLevel != "open") || strings.Contains(symbol.Identifier.Precise, "::SYNTHESIZED::") {
			continue
		}
		result.total++
		if len(symbol.DocComment) > 0 {
			result.documented++
		}
	}
	return result, nil
}
