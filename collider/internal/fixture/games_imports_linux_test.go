package fixture

import (
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

var excludedGamesAPIs = []string{
	"SetUserObjectInformationA", "GetConsoleMode", "GetConsoleOutputCP", "SetConsoleOutputCP",
	"timeBeginPeriod", "timeEndPeriod", "timeGetDevCaps",
	"OpenThreadWaitChainSession", "GetThreadWaitChain", "PathIsRelativeA", "PathIsRelativeW",
	"GetPhysicallyInstalledSystemMemory", "SHGetKnownFolderPath",
	"QueryInterruptTimePrecise", "QueryUnbiasedInterruptTimePrecise",
	"GetNamedPipeHandleStateA", "GetNamedPipeHandleStateW",
	"PathFindFileNameW",
}

// Follow the fixture and runtime DLLs. These known exclusions catch regressions
// before the authoritative GDK link and validation, which remain required.
func auditGamesImports(t *testing.T, exe, runtime string) {
	t.Helper()
	local := map[string]string{}
	for _, dir := range []string{runtime, filepath.Dir(exe)} {
		files, err := os.ReadDir(dir)
		if err != nil {
			t.Fatal(err)
		}
		for _, f := range files {
			if strings.EqualFold(filepath.Ext(f.Name()), ".dll") {
				local[strings.ToLower(f.Name())] = filepath.Join(dir, f.Name())
			}
		}
	}
	seen := map[string]bool{}
	var visit func(string, string)
	visit = func(path, chain string) {
		if seen[path] {
			return
		}
		seen[path] = true
		chain += filepath.Base(path)
		out, err := exec.CommandContext(t.Context(), "llvm-readobj-21", "--coff-imports", path).CombinedOutput()
		if err != nil || !strings.Contains(string(out), "Format: COFF-x86-64") {
			t.Fatalf("%s: %v\n%s", chain, err, out)
		}
		var dll string
		for _, line := range strings.Split(string(out), "\n") {
			fields := strings.Fields(line)
			if len(fields) < 2 {
				continue
			}
			switch fields[0] {
			case "Name:":
				dll = strings.ToLower(fields[1])
				if file, ok := local[dll]; ok {
					visit(file, chain+" -> ")
				} else if strings.HasPrefix(dll, "swift") || strings.HasPrefix(dll, "foundation") || dll == "dispatch.dll" || dll == "nucleusinput.dll" || dll == "callbackprobe.dll" {
					t.Errorf("%s -> missing %s", chain, dll)
				}
			case "Symbol:":
				if slices.Contains(excludedGamesAPIs, fields[1]) {
					t.Errorf("%s -> %s!%s", chain, dll, fields[1])
				}
			}
		}
	}
	visit(exe, "")
	t.Logf("inspected %d PE images", len(seen))
}
