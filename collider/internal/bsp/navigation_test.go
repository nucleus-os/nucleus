package bsp

import (
	"bufio"
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/environmenttest"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Navigate from a client to a dependency compiled in another checkout.
// Keep the original source around so a stale but valid path fails the test.
func TestCheckoutNavigation(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("no editor toolchain is provisioned on Windows yet")
	}
	host, err := role.Host()
	if err != nil {
		t.Fatal(err)
	}
	graph, err := framework.NewGraph(framework.Declarations{
		Modules: []framework.Module{
			{Name: "Provider", Kind: framework.Library, Path: "provider"},
			{Name: "Consumer", Kind: framework.Library, Path: "consumer", Imports: framework.Imports("Provider")},
		},
		Products: framework.Imports("Consumer"),
	})
	if err != nil {
		t.Fatal(err)
	}
	build := framework.Build{Graph: graph, Role: host, Configuration: framework.Release}
	// The one tree an editor reads is the toolchain's, which the test
	// holds for the language server and for its build server alike.
	leased := func(tree string) func(context.Context, string) (string, error) {
		return func(_ context.Context, name string) (string, error) {
			if name != linuxroot.Swift {
				return "", fmt.Errorf("unexpected editor tree %s", name)
			}
			return tree, nil
		}
	}
	// The language server starts this test binary as its build server.
	if args := flag.Args(); len(args) == 4 && args[0] == "bsp" {
		root, product, tree := args[1], args[2], args[3]
		resolve := func(context.Context, []string) (*task.Env, func(), error) {
			env := &task.Env{Workspace: root, Environment: leased(tree), Fetch: func(_ context.Context, producer, slot string) (string, error) {
				if producer != build.CompileTask("Provider") || slot != "module" {
					return "", fmt.Errorf("unexpected editor input %s:%s", producer, slot)
				}
				return product, nil
			}}
			return env, func() {}, nil
		}
		server := Server{Workspace: root, Tree: tree, Build: build, Resolve: resolve, Log: os.Stderr}
		if err := server.Serve(t.Context(), os.Stdin, os.Stdout); err != nil {
			t.Fatal(err)
		}
		return
	}
	// Bound the whole exchange, including a cold Swift module cache
	// and indexing alongside the other race-instrumented packages.
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Minute)
	defer cancel()
	dir := t.TempDir()
	root, err := filepath.EvalSymlinks(dir)
	if err != nil {
		t.Fatal(err)
	}
	compiler := exec.CommandContext(ctx, "/usr/bin/xcrun", "swiftc")
	editor := exec.CommandContext(ctx, "/usr/bin/xcrun", "sourcekit-lsp", "--bypass-workspace-trust")
	var tree string
	if host == role.Linux {
		tree = environmenttest.Tree(t, linuxroot.Swift)
		compiler = exec.CommandContext(ctx, filepath.Join(tree, "usr", "bin", "swiftc"))
		editor = exec.CommandContext(ctx, filepath.Join(tree, "usr", "bin", "sourcekit-lsp"))
	}
	write := func(path, content string) string {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0644); err != nil {
			t.Fatal(err)
		}
		return path
	}
	const api = "public func answer() -> Int { 42 }\n"
	const client = "import Provider\nfunc use() -> Int { answer() }\n"
	original := t.TempDir()
	write(filepath.Join(original, "provider", "Provider.swift"), api)
	modules, product := t.TempDir(), filepath.Join(t.TempDir(), "module.tar")
	flags, _, err := build.EditorArguments(ctx, &task.Env{Workspace: original, Environment: leased(tree)}, graph.Module("Provider"), filepath.Join(original, "editor"))
	if err != nil {
		t.Fatal(err)
	}
	compiler.Args = append(compiler.Args, flags...)
	compiler.Args = append(compiler.Args, "-emit-module", "-avoid-emit-module-source-info",
		"-emit-module-path", filepath.Join(modules, "Provider.swiftmodule"))
	compiler.Dir = original
	if out, err := compiler.CombinedOutput(); err != nil {
		t.Fatalf("compile provider: %v %s", err, out)
	}
	if err := archive.Write(modules, product); err != nil {
		t.Fatal(err)
	}
	provider := write(filepath.Join(root, "provider", "Provider.swift"), api)
	consumer := write(filepath.Join(root, "consumer", "Consumer.swift"), client)
	config, err := json.Marshal(map[string]any{
		"name": "Collider", "version": "1", "bspVersion": "2.2.0", "languages": []string{"swift"},
		"argv": []string{os.Args[0], "-test.run=^TestCheckoutNavigation$", "--", "bsp", root, product, tree},
	})
	if err != nil {
		t.Fatal(err)
	}
	write(filepath.Join(root, ".bsp", "collider.json"), string(config))
	editor.Dir, editor.Stderr = root, os.Stderr
	in, err := editor.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	out, err := editor.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := editor.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		in.Close()
		cancel()
		editor.Wait()
	}()
	writer, reader := Server{out: in}, bufio.NewReader(out)
	call := func(id, method, params string) any {
		t.Helper()
		if err := writer.send(message{JSONRPC: "2.0", ID: json.RawMessage(id), Method: method, Params: json.RawMessage(params)}); err != nil {
			t.Fatal(err)
		}
		for id != "" {
			reply, err := read(reader)
			if err != nil {
				t.Fatalf("%s: %v (context: %v)", method, err, ctx.Err())
			}
			if reply.Method != "" {
				t.Logf("editor: %s %.512s", reply.Method, reply.Params)
			}
			if reply.Method != "" && len(reply.ID) > 0 {
				if err := writer.send(message{JSONRPC: "2.0", ID: reply.ID, Result: json.RawMessage("null")}); err != nil {
					t.Fatal(err)
				}
			} else if string(reply.ID) == id {
				if reply.Error != nil {
					t.Fatalf("%s: %v", method, reply.Error)
				}
				return reply.Result
			}
		}
		return nil
	}
	call("1", "initialize", fmt.Sprintf(`{"rootUri":%q,"capabilities":{}}`, fileURI(root)))
	call("", "initialized", "{}")
	call("", "textDocument/didOpen", fmt.Sprintf(`{"textDocument":{"uri":%q,"languageId":"swift","version":1,"text":%q}}`, fileURI(consumer), client))
	call("2", "workspace/synchronize", `{"index":true}`)
	got := call("3", "textDocument/definition", fmt.Sprintf(`{"textDocument":{"uri":%q},"position":{"line":1,"character":22}}`, fileURI(consumer)))
	locations, ok := got.([]any)
	var location map[string]any
	if ok && len(locations) == 1 {
		location, _ = locations[0].(map[string]any)
	}
	if location["uri"] != fileURI(provider) {
		t.Logf("compiler diagnostics: %v", call("5", "textDocument/diagnostic", fmt.Sprintf(`{"textDocument":{"uri":%q}}`, fileURI(consumer))))
		t.Errorf("definition: %v, want %s", got, provider)
	}
	call("4", "shutdown", "null")
	call("", "exit", "null")
}
