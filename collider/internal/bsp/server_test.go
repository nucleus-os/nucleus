package bsp

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
)

// exchange sends requests to a server and returns its responses by id.
func exchange(t *testing.T, server *Server, requests ...map[string]any) map[float64]map[string]any {
	t.Helper()
	var in strings.Builder
	for _, request := range append(requests, map[string]any{"jsonrpc": "2.0", "method": "build/exit"}) {
		body, err := json.Marshal(request)
		if err != nil {
			t.Fatal(err)
		}
		fmt.Fprintf(&in, "Content-Length: %d\r\n\r\n%s", len(body), body)
	}
	reader, writer := io.Pipe()
	done := make(chan error, 1)
	go func() {
		done <- server.Serve(context.Background(), strings.NewReader(in.String()), writer)
		writer.Close()
	}()
	responses := map[float64]map[string]any{}
	buffered := bufio.NewReader(reader)
	for {
		response, err := read(buffered)
		if err == io.EOF {
			break
		}
		if err != nil {
			t.Fatal(err)
		}
		var decoded map[string]any
		data, _ := json.Marshal(response)
		if err := json.Unmarshal(data, &decoded); err != nil {
			t.Fatal(err)
		}
		responses[decoded["id"].(float64)] = decoded
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	return responses
}

func TestSourcesListEveryFileAndEncodeEmptyListsAsArrays(t *testing.T) {
	workspace := t.TempDir()
	for _, file := range []string{"lib/A.swift", "lib/include/a.h", "empty/.keep", "tests/T.swift"} {
		path := filepath.Join(workspace, file)
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, nil, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	graph, err := framework.NewGraph(framework.Declarations{Modules: []framework.Module{
		{Name: "Lib", Kind: framework.Library, Path: "lib"},
		{Name: "Empty", Kind: framework.Library, Path: "empty"},
		{Name: "LibTests", Kind: framework.TestSuite, Path: "tests", Imports: []framework.Import{{Name: "Lib"}, {Name: "Empty"}}},
	}})
	if err != nil {
		t.Fatal(err)
	}
	server := &Server{Build: framework.Build{Graph: graph, Configuration: framework.Debug, Role: role.MacOS}, Workspace: workspace, Log: io.Discard}
	responses := exchange(t, server,
		map[string]any{"jsonrpc": "2.0", "id": 1, "method": "buildTarget/sources", "params": map[string]any{
			"targets": []any{map[string]string{"uri": scheme + "Lib"}, map[string]string{"uri": scheme + "Empty"}},
		}},
		map[string]any{"jsonrpc": "2.0", "id": 2, "method": "build/shutdown"},
		map[string]any{"jsonrpc": "2.0", "id": 3, "method": "buildTarget/sources", "params": map[string]any{
			"targets": []any{map[string]string{"uri": scheme + "Missing"}},
		}},
	)
	items := responses[1]["result"].(map[string]any)["items"].([]any)
	var lib []string
	for _, source := range items[0].(map[string]any)["sources"].([]any) {
		entry := source.(map[string]any)
		lib = append(lib, strings.TrimPrefix(entry["uri"].(string), fileURI(workspace)+"/")+":"+entry["data"].(map[string]any)["kind"].(string))
	}
	if strings.Join(lib, " ") != "lib/A.swift:source lib/include/a.h:header" {
		t.Fatalf("Lib sources: %v", lib)
	}
	if sources, ok := items[1].(map[string]any)["sources"].([]any); !ok || len(sources) != 0 {
		t.Fatalf("an empty target's sources must be an array: %#v", items[1])
	}
	if result, ok := responses[2]["result"].(map[string]any); !ok || len(result) != 0 || responses[2]["error"] != nil {
		t.Fatalf("shutdown must answer an empty object, as SourceKit-LSP decodes a void result: %#v", responses[2])
	}
	if responses[3]["error"] == nil {
		t.Fatalf("an unknown target must be an error: %#v", responses[3])
	}
}

func TestEverySourceIndexesUnderItsOwnOutput(t *testing.T) {
	workspace := t.TempDir()
	for _, file := range []string{"lib/A.swift", "lib/B.swift", "lib/c.c", "lib/include/a.h"} {
		path := filepath.Join(workspace, file)
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, nil, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	graph, err := framework.NewGraph(framework.Declarations{
		Modules:  []framework.Module{{Name: "Lib", Kind: framework.Library, Path: "lib"}},
		Products: []framework.Import{{Name: "Lib"}},
	})
	if err != nil {
		t.Fatal(err)
	}
	server := &Server{Build: framework.Build{Graph: graph, Configuration: framework.Release, Role: role.MacOS}, Workspace: workspace, Log: io.Discard}
	target := []any{map[string]string{"uri": scheme + "Lib"}}
	responses := exchange(t, server,
		map[string]any{"jsonrpc": "2.0", "id": 1, "method": "buildTarget/sources", "params": map[string]any{"targets": target}},
		map[string]any{"jsonrpc": "2.0", "id": 2, "method": "buildTarget/outputPaths", "params": map[string]any{"targets": target}},
	)
	outputs := map[string]bool{}
	for _, source := range responses[1]["result"].(map[string]any)["items"].([]any)[0].(map[string]any)["sources"].([]any) {
		data := source.(map[string]any)["data"].(map[string]any)
		output, _ := data["outputPath"].(string)
		if data["kind"] == "header" {
			if output != "" {
				t.Fatalf("a header has an output: %v", data)
			}
			continue
		}
		if output == "" || outputs[output] {
			t.Fatalf("%v: output %q missing or shared", source, output)
		}
		outputs[output] = true
	}
	if len(outputs) != 3 {
		t.Fatalf("outputs %v", outputs)
	}
	reported := responses[2]["result"].(map[string]any)["items"].([]any)[0].(map[string]any)["outputPaths"].([]any)
	if len(reported) != len(outputs) {
		t.Fatalf("outputPaths %v, sources' outputs %v", reported, outputs)
	}
	for _, path := range reported {
		if !outputs[path.(string)] {
			t.Fatalf("outputPaths names %v, which no source has", path)
		}
	}
}
