package release

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/environmenttest"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Use the actual digester. A successful exit on removal would let the
// release check approve a binary incompatible with an existing client.
func TestCompatibility(t *testing.T) {
	dir := t.TempDir()
	env := &task.Env{
		Fetch: func(ctx context.Context, producer, mode string) (string, error) {
			return filepath.Join(dir, "length."+mode+".json"), nil
		},
		Execute: func(ctx context.Context, actions []task.Action) error {
			for _, action := range actions {
				if out, err := action.Command.Exec().CombinedOutput(); err != nil {
					return fmt.Errorf("%s: %w: %s", action.Name, err, out)
				}
			}
			return nil
		},
	}
	// The role's toolchain runs in what its release check uses.
	var owner string
	switch runtime.GOOS {
	case "linux":
		owner = role.Linux
		env.Environment = environmenttest.Trees(t, linuxroot.Compile.Trees()...)
	case "darwin":
		owner = role.MacOS
		baseline, err := role.Load("../../..")
		if err != nil {
			t.Fatal(err)
		}
		env.Baseline = baseline
	default:
		t.Skip("native SDK role required")
	}
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	env.Workspace = workspace
	tools, err := roleTools(t.Context(), env, owner, dir)
	if err != nil {
		t.Fatal(err)
	}
	cache := filepath.Join(dir, "module-cache")
	run := func(tool string, args ...string) (string, error) {
		out, err := tools.command(tool, dir, append(args, "-module-cache-path", cache)...).Exec().CombinedOutput()
		return string(out), err
	}
	must := func(tool string, args ...string) {
		t.Helper()
		if out, err := run(tool, args...); err != nil {
			t.Fatalf("%s: %v: %s", tool, err, out)
		}
	}
	for _, method := range []string{"distance", "length"} {
		if err := os.WriteFile(filepath.Join(dir, "Fixture.swift"), []byte("public func "+method+"() -> Int { 1 }\n"), 0644); err != nil {
			t.Fatal(err)
		}
		must("swiftc", "-enable-library-evolution", "-emit-module", "Fixture.swift")
		for _, mode := range []string{"api", "abi"} {
			args := []string{"-dump-sdk", "-module", "Fixture", "-I", dir, "-abort-on-module-fail", "-o", method + "." + mode + ".json"}
			if mode == "abi" {
				args = append(args, "-abi")
			}
			must("swift-api-digester", args...)
		}
	}
	// The comparison reads its baselines from the checkout it is given.
	env.Workspace = dir
	if err := os.MkdirAll(filepath.Join(dir, Baselines), 0755); err != nil {
		t.Fatal(err)
	}
	// Change one baseline at a time so a failure in the first check cannot
	// disguise a missing second check.
	for _, changed := range []string{"api", "abi", "recorded"} {
		t.Run(changed, func(t *testing.T) {
			for _, mode := range contracts {
				method := "length"
				if mode == changed {
					method = "distance"
				}
				if err := compress(filepath.Join(dir, method+"."+mode+".json"), filepath.Join(dir, Baselines, ContractFile(owner, mode))); err != nil {
					t.Fatal(err)
				}
			}
			err := compare(t.Context(), env, tools, "check", owner, "report", dir)
			if changed == "recorded" {
				if err != nil {
					t.Fatal(err)
				}
			} else if err == nil || !strings.Contains(err.Error(), "distance") || !strings.Contains(err.Error(), "check."+changed) {
				t.Fatalf("expected diagnostic naming distance, got %v", err)
			}
		})
	}
}

func TestFacadeCompatibility(t *testing.T) {
	one := []byte(`{"ABIRoot":{"children":[{"kind":"Import","moduleName":"Shapes"}]}}`)
	both := []byte(`{"ABIRoot":{"children":[{"kind":"Import","moduleName":"Shapes"},{"kind":"Import","moduleName":"Drawing"}]}}`)
	if removed, err := removedModules(one, both); err != nil || len(removed) > 0 {
		t.Fatal(removed, err)
	}
	if removed, err := removedModules(both, one); err != nil || !slices.Equal(removed, []string{"Drawing"}) {
		t.Fatalf("expected the missing facade, got %v, %v", removed, err)
	}
	for _, bad := range []string{"", "{}", "null"} {
		if _, err := removedModules([]byte(bad), one); err == nil {
			t.Fatalf("accepted invalid baseline %q", bad)
		}
	}
}

// What a package breaks decides the number its version takes, so a removal
// must be named, an addition must not count, and a comparison that was never
// made must not pass for a compatible one.
func TestBreaks(t *testing.T) {
	var digester string
	switch runtime.GOOS {
	case "linux":
		digester = filepath.Join(environmenttest.Tree(t, linuxroot.Swift), "usr/bin/swift-api-digester")
	case "darwin":
		path, err := exec.Command("xcrun", "--find", "swift-api-digester").Output()
		if err != nil {
			t.Fatal(err)
		}
		digester = strings.TrimSpace(string(path))
	default:
		t.Skip("a Swift toolchain is required")
	}
	root := t.TempDir()
	// pkg is an unpacked package whose roles each declare these functions.
	pkg := func(name string, roles map[string][]string) string {
		t.Helper()
		dir := filepath.Join(root, name)
		if err := os.MkdirAll(filepath.Join(dir, "abi"), 0755); err != nil {
			t.Fatal(err)
		}
		for owner, functions := range roles {
			children := []string{`{"kind":"Import","name":"Swift","printedName":"Swift","declKind":"Import","moduleName":"Shapes"}`}
			for _, function := range functions {
				symbol := fmt.Sprintf("s6Shapes%d%sSiyF", len(function), function)
				children = append(children, fmt.Sprintf(`{"kind":"Function","name":%q,"printedName":"%s()",`+
					`"children":[{"kind":"TypeNominal","name":"Int","printedName":"Swift.Int","usr":"s:Si"}],`+
					`"declKind":"Func","usr":"s:%s","mangledName":"$%s","moduleName":"Shapes","funcSelfKind":"NonMutating"}`,
					function, function, symbol[1:], symbol))
			}
			plain := filepath.Join(root, "descriptor.json")
			text := `{"ABIRoot":{"kind":"Root","name":"Shapes","printedName":"Shapes","children":[` + strings.Join(children, ",") +
				`],"json_format_version":8},"ConstValues":[]}`
			if err := os.WriteFile(plain, []byte(text), 0644); err != nil {
				t.Fatal(err)
			}
			for _, mode := range contracts {
				if err := compress(plain, filepath.Join(dir, "abi", ContractFile(owner, mode))); err != nil {
					t.Fatal(err)
				}
			}
		}
		return dir
	}
	both := func(functions ...string) map[string][]string {
		return map[string][]string{role.Linux: functions, role.MacOS: functions}
	}
	owners := []string{role.Linux, role.MacOS}
	previous := pkg("previous", both("area", "length"))
	for name, test := range map[string]struct {
		roles map[string][]string
		want  []string
	}{
		"same":     {both("area", "length"), nil},
		"addition": {both("area", "length", "width"), nil},
		"removal":  {both("area"), []string{"func length() has been removed"}},
		"one role": {map[string][]string{role.Linux: {"area"}, role.MacOS: {"area", "length"}}, []string{"func length() has been removed on linux-x86_64"}},
	} {
		t.Run(name, func(t *testing.T) {
			got, err := Breaks(t.Context(), digester, previous, pkg("candidate "+name, test.roles), owners)
			if err != nil || !slices.Equal(got, test.want) {
				t.Fatalf("got %q, %v, want %q", got, err, test.want)
			}
		})
	}
	changed := pkg("changed", both("area"))
	// Only the roles asked for are compared, and each must have interfaces.
	linuxAlone := pkg("linux alone", map[string][]string{role.Linux: {"area", "length"}})
	if got, err := Breaks(t.Context(), digester, previous, linuxAlone, []string{role.Linux}); err != nil || len(got) > 0 {
		t.Fatalf("the role that changed nothing breaks %q: %v", got, err)
	}
	if got, err := Breaks(t.Context(), digester, previous, linuxAlone, owners); err == nil {
		t.Fatalf("a package without a role's interfaces was compared: %q", got)
	}
	if got, err := Breaks(t.Context(), "/usr/bin/false", previous, changed, owners); err == nil {
		t.Fatalf("a digester that failed reported %q", got)
	}
	if got, err := Breaks(t.Context(), digester, t.TempDir(), changed, owners); err == nil {
		t.Fatalf("a package without interfaces was compared: %q", got)
	}
	// The checkout's baselines name the same breaks, and accepting them
	// leaves the other role's alone and nothing beside them.
	workspace := t.TempDir()
	if err := os.CopyFS(filepath.Join(workspace, Baselines), os.DirFS(filepath.Join(previous, "abi"))); err != nil {
		t.Fatal(err)
	}
	reports := map[string]string{}
	for _, mode := range contracts {
		data, err := readContract(filepath.Join(changed, "abi", ContractFile(role.Linux, mode)))
		if err != nil {
			t.Fatal(err)
		}
		reports[mode] = filepath.Join(root, "measured."+mode+".json")
		if err := os.WriteFile(reports[mode], data, 0644); err != nil {
			t.Fatal(err)
		}
	}
	broken := func(owner string) []string {
		t.Helper()
		got, err := BaselineBreaks(t.Context(), digester, workspace, owner, reports)
		if err != nil {
			t.Fatal(err)
		}
		return got
	}
	want := []string{"func length() has been removed"}
	if got := broken(role.Linux); !slices.Equal(got, want) {
		t.Fatalf("the baselines name %q, want %q", got, want)
	}
	if err := AcceptBaselines(workspace, role.Linux, reports); err != nil {
		t.Fatal(err)
	}
	if got := broken(role.Linux); len(got) > 0 {
		t.Fatalf("accepted baselines still name %q", got)
	}
	if got := broken(role.MacOS); !slices.Equal(got, want) {
		t.Fatalf("accepting one role changed another, which names %q", got)
	}
	if entries, err := os.ReadDir(filepath.Join(workspace, Baselines)); err != nil || len(entries) != 4 {
		t.Fatalf("accepting left %v: %v", entries, err)
	}
}
