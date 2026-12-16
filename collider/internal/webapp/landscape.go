package webapp

import (
	"os"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/webframework"
	"github.com/nucleus-os/nucleus/collider/internal/webtools"
)

const effect = trial + "EffectRecording.swift"

// EffectContext gives the browser and native reference the same trial
// extension in the file that owns the private recording state.
func EffectContext(root, source, destination string) error {
	data, err := os.ReadFile(source)
	if err != nil {
		return err
	}
	extra, err := os.ReadFile(filepath.Join(root, effect))
	if err != nil {
		return err
	}
	return os.WriteFile(destination, append(data, extra...), 0644)
}

// Only Landscape records a private runtime effect. Compile its copy of
// NucleusUI against the shared dependencies, replacing both the module
// and object for this one link. No other client sees the extension.
func (a application) landscapeUI(w *webtools.Workspace) error {
	files, err := a.Sources(w.Root, "NucleusUI")
	if err != nil {
		return err
	}
	for i, path := range files {
		files[i] = "/repo" + strings.TrimPrefix(path, w.Root)
	}
	files, err = webframework.AdaptUI(w, files)
	if err != nil {
		return err
	}
	for i, path := range files {
		if filepath.Base(path) == "GraphicsContext.swift" {
			source := w.Root + strings.TrimPrefix(path, "/repo")
			if err := EffectContext(w.Root, source, w.Dir+"/GraphicsContext.swift"); err != nil {
				return err
			}
			files[i] = "/work/GraphicsContext.swift"
		}
	}
	flags := append(webframework.Flags("/sdk"), "-I", "/frameworks")
	flags = append(flags, a.UIImports("/repo", "/frameworks")...)
	flags = append(flags, a.Arguments("NucleusUI")...)
	return w.Run(task.Compile, "/work", webframework.Compiler, append(flags, files...)...)
}
