// Package bsp serves Bitmeadow's frameworks to editors over the Build Server
// Protocol, with SourceKit-LSP's extensions: each module is a target, a
// prepare resolves its dependencies through Collider, and a file's compiler
// arguments are the ones its compile task passes.
package bsp

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"net/url"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Resolver resolves the tasks named by patterns and returns the environment
// their outputs are read through, and a function that releases them.
type Resolver func(ctx context.Context, patterns []string) (*task.Env, func(), error)

// Server answers one editor's requests.
type Server struct {
	Build     framework.Build
	Workspace string
	// Tree is the Swift toolchain tree's directory on a Linux host, which
	// holds the SourceKit-LSP the editor runs.
	Tree string
	// Xcode is the Xcode the macOS role declares, whose toolchain the
	// editor registers on a Mac.
	Xcode   string
	Resolve Resolver
	Log     io.Writer

	write    sync.Mutex
	out      io.Writer
	resolve  sync.Mutex
	mu       sync.Mutex
	prepared map[string]*arguments
}

type arguments struct {
	swift []string
	clang map[string][]string
}

type message struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
	Result  any             `json:"result,omitempty"`
	Error   *responseError  `json:"error,omitempty"`
}

type responseError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

type identifier struct {
	URI string `json:"uri"`
}

const scheme = "collider://framework/"

// Serve answers requests read from in until the editor exits.
func (server *Server) Serve(ctx context.Context, in io.Reader, out io.Writer) error {
	server.out, server.prepared = out, map[string]*arguments{}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	reader := bufio.NewReader(in)
	var pending sync.WaitGroup
	defer pending.Wait()
	for {
		request, err := read(reader)
		if err != nil {
			if errors.Is(err, io.EOF) {
				return nil
			}
			return err
		}
		if request.Method == "build/exit" {
			return nil
		}
		if request.ID == nil {
			continue // Notifications need no answer.
		}
		pending.Go(func() {
			result, err := server.handle(ctx, request)
			if err != nil {
				fmt.Fprintf(server.Log, "bsp: %s: %v\n", request.Method, err)
			}
			response := message{JSONRPC: "2.0", ID: request.ID, Result: result}
			if err != nil {
				response.Result = nil
				response.Error = &responseError{Code: -32603, Message: err.Error()}
			} else if result == nil {
				response.Result = json.RawMessage("null")
			}
			if err := server.send(response); err != nil {
				fmt.Fprintf(server.Log, "bsp: %v\n", err)
			}
		})
	}
}

// empty answers a request whose response carries nothing: SourceKit-LSP
// decodes a void result from an empty object, never from null.
type empty struct{}

func (server *Server) handle(ctx context.Context, request message) (any, error) {
	switch request.Method {
	case "build/initialize":
		return server.initialize(), nil
	case "build/shutdown", "workspace/waitForBuildSystemUpdates":
		return empty{}, nil
	case "workspace/buildTargets":
		return server.targets(ctx)
	case "buildTarget/sources":
		var params struct{ Targets []identifier }
		if err := json.Unmarshal(request.Params, &params); err != nil {
			return nil, err
		}
		return server.sources(params.Targets)
	case "buildTarget/outputPaths":
		var params struct{ Targets []identifier }
		if err := json.Unmarshal(request.Params, &params); err != nil {
			return nil, err
		}
		return server.outputPaths(params.Targets)
	case "buildTarget/prepare":
		var params struct{ Targets []identifier }
		if err := json.Unmarshal(request.Params, &params); err != nil {
			return nil, err
		}
		for _, target := range params.Targets {
			if _, err := server.prepare(ctx, target, true); err != nil {
				return nil, err
			}
		}
		return empty{}, nil
	case "textDocument/sourceKitOptions":
		var params struct {
			TextDocument identifier `json:"textDocument"`
			Target       identifier `json:"target"`
		}
		if err := json.Unmarshal(request.Params, &params); err != nil {
			return nil, err
		}
		return server.options(ctx, params.Target, params.TextDocument)
	}
	return nil, fmt.Errorf("unsupported method %s", request.Method)
}

func (server *Server) initialize() any {
	directory := filepath.Join(server.Workspace, ".bitmeadow", "bsp")
	return map[string]any{
		"displayName": "Collider", "version": "1", "bspVersion": "2.2.0",
		"capabilities": map[string]any{"languageIds": []string{"swift", "c", "cpp", "objective-c", "objective-cpp"}},
		"dataKind":     "sourceKit",
		"data": map[string]any{
			"indexDatabasePath":        filepath.Join(directory, "index", "database"),
			"indexStorePath":           filepath.Join(directory, "index", "store"),
			"sourceKitOptionsProvider": true,
			"prepareProvider":          true,
			"outputPathsProvider":      true,
		},
	}
}

func (server *Server) targets(ctx context.Context) (any, error) {
	toolchain, err := server.Build.Toolchain(server.Xcode, server.Workspace, server.Tree)
	if err != nil {
		return nil, err
	}
	targets := []any{}
	for _, module := range server.Build.EditorModules() {
		dependencies := []identifier{}
		for _, name := range server.Build.CompileDependencies(module) {
			if module := server.Build.Graph.Module(name); module.Kind != framework.SystemLibrary && module.Package == "" {
				dependencies = append(dependencies, identifier{scheme + name})
			}
		}
		tag := map[framework.Kind]string{framework.TestSuite: "test", framework.Executable: "application"}[module.Kind]
		if tag == "" {
			tag = "library"
		}
		targets = append(targets, map[string]any{
			"id": identifier{scheme + module.Name}, "displayName": module.Name,
			"baseDirectory": fileURI(filepath.Join(server.Workspace, module.Path)),
			"tags":          []string{tag}, "languageIds": []string{"swift", "c", "cpp"},
			"dependencies": dependencies,
			"capabilities": map[string]bool{"canCompile": true, "canTest": module.Kind == framework.TestSuite},
			"dataKind":     "sourceKit", "data": map[string]string{"toolchain": directoryURI(toolchain)},
		})
	}
	return map[string]any{"targets": targets}, nil
}

func (server *Server) sources(targets []identifier) (any, error) {
	items := []any{}
	for _, target := range targets {
		module, err := server.module(target)
		if err != nil {
			return nil, err
		}
		files, err := server.Build.EditorSources(server.Workspace, module)
		if err != nil {
			return nil, err
		}
		sources := []any{}
		for _, file := range files {
			language, kind := languages[filepath.Ext(file)], "source"
			data := map[string]string{"language": language, "kind": kind}
			if strings.HasPrefix(filepath.Ext(file), ".h") {
				data["kind"] = "header"
			} else {
				data["outputPath"] = server.outputPath(module, file)
			}
			sources = append(sources, map[string]any{
				"uri": fileURI(file), "kind": 1, "generated": false,
				"dataKind": "sourceKit", "data": data,
			})
		}
		items = append(items, map[string]any{"target": target, "sources": sources})
	}
	return map[string]any{"items": items}, nil
}

// outputPath is the output SourceKit-LSP indexes file under. Each source
// needs its own: the index names a unit after its output, so sources that
// shared one would overwrite each other's units, leaving one file of each
// module indexed. Nothing is written there.
func (server *Server) outputPath(module framework.Module, file string) string {
	relative, err := filepath.Rel(server.Workspace, file)
	if err != nil {
		relative = filepath.Base(file)
	}
	return filepath.Join(server.Workspace, ".bitmeadow", "bsp", "outputs", module.Name, relative+".o")
}

// outputPaths are the outputs of targets' sources, which tell the index
// which units belong to each target.
func (server *Server) outputPaths(targets []identifier) (any, error) {
	items := []any{}
	for _, target := range targets {
		module, err := server.module(target)
		if err != nil {
			return nil, err
		}
		files, err := server.Build.EditorSources(server.Workspace, module)
		if err != nil {
			return nil, err
		}
		paths := []string{}
		for _, file := range files {
			if !strings.HasPrefix(filepath.Ext(file), ".h") {
				paths = append(paths, server.outputPath(module, file))
			}
		}
		items = append(items, map[string]any{"target": target, "outputPaths": paths})
	}
	return map[string]any{"items": items}, nil
}

var languages = map[string]string{
	".swift": "swift", ".c": "c", ".h": "c", ".cpp": "cpp", ".cc": "cpp", ".hpp": "cpp", ".m": "objective-c", ".mm": "objective-cpp",
}

// prepare resolves a target's dependencies and records its compiler
// arguments, once unless again asks for a fresh resolution.
func (server *Server) prepare(ctx context.Context, target identifier, again bool) (*arguments, error) {
	module, err := server.module(target)
	if err != nil {
		return nil, err
	}
	server.mu.Lock()
	prepared, ok := server.prepared[module.Name]
	server.mu.Unlock()
	if ok && !again {
		return prepared, nil
	}
	// Collider resolves one plan at a time in a checkout.
	server.resolve.Lock()
	defer server.resolve.Unlock()
	env, release, err := server.Resolve(ctx, server.Build.EditorNeeds(module))
	if err != nil {
		return nil, err
	}
	defer release()
	directory := filepath.Join(server.Workspace, ".bitmeadow", "bsp", server.Build.Configuration.Name+"."+server.Build.Role, module.Name)
	swift, clang, err := server.Build.EditorArguments(ctx, env, module, directory)
	if err != nil {
		return nil, err
	}
	prepared = &arguments{swift: swift, clang: clang}
	server.mu.Lock()
	server.prepared[module.Name] = prepared
	server.mu.Unlock()
	return prepared, nil
}

func (server *Server) options(ctx context.Context, target, document identifier) (any, error) {
	prepared, err := server.prepare(ctx, target, false)
	if err != nil {
		return nil, err
	}
	path, err := filePath(document.URI)
	if err != nil {
		return nil, err
	}
	args := prepared.swift
	if filepath.Ext(path) != ".swift" {
		args = prepared.clang[path]
		if args == nil && len(prepared.clang) > 0 {
			// A header analyzes with its module's flags.
			first := prepared.clang[slices.Sorted(maps.Keys(prepared.clang))[0]]
			args = append(slices.Clone(first[:len(first)-1]), path)
		}
	}
	if args == nil {
		return nil, nil
	}
	return map[string]any{"compilerArguments": args, "workingDirectory": server.Workspace}, nil
}

func (server *Server) module(target identifier) (framework.Module, error) {
	name, ok := strings.CutPrefix(target.URI, scheme)
	if !ok {
		return framework.Module{}, fmt.Errorf("unknown target %s", target.URI)
	}
	for _, module := range server.Build.EditorModules() {
		if module.Name == name {
			return module, nil
		}
	}
	return framework.Module{}, fmt.Errorf("unknown target %s", target.URI)
}

// fileURI names a file. A Windows path starts with its drive, which the URI
// holds below the root.
func fileURI(path string) string {
	path = filepath.ToSlash(path)
	if filepath.VolumeName(path) != "" {
		path = "/" + path
	}
	return (&url.URL{Scheme: "file", Path: path}).String()
}

// directoryURI names a directory as SourceKit-LSP's registry does, with a
// trailing slash, so the two compare equal.
func directoryURI(path string) string {
	return fileURI(strings.TrimSuffix(filepath.ToSlash(path), "/") + "/")
}

func filePath(uri string) (string, error) {
	parsed, err := url.Parse(uri)
	if err != nil || parsed.Scheme != "file" {
		return "", fmt.Errorf("not a file URI: %s", uri)
	}
	path := filepath.FromSlash(parsed.Path)
	if below := strings.TrimPrefix(path, `\`); filepath.VolumeName(below) != "" {
		path = below
	}
	return path, nil
}

func read(reader *bufio.Reader) (message, error) {
	length := -1
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			return message{}, err
		}
		line = strings.TrimRight(line, "\r\n")
		if line == "" {
			break
		}
		if value, ok := strings.CutPrefix(line, "Content-Length:"); ok {
			if length, err = strconv.Atoi(strings.TrimSpace(value)); err != nil {
				return message{}, err
			}
		}
	}
	if length < 0 {
		return message{}, errors.New("bsp: message without Content-Length")
	}
	body := make([]byte, length)
	if _, err := io.ReadFull(reader, body); err != nil {
		return message{}, err
	}
	var request message
	return request, json.Unmarshal(body, &request)
}

func (server *Server) send(response message) error {
	body, err := json.Marshal(response)
	if err != nil {
		return err
	}
	server.write.Lock()
	defer server.write.Unlock()
	_, err = fmt.Fprintf(server.out, "Content-Length: %d\r\n\r\n%s", len(body), body)
	return err
}
