package windowsapi

import (
	"archive/zip"
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/microsoft/go-winmd/winmd"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const recipe = identity.Module + "/internal/windowsapi"

// Metadata is Microsoft's Win32 metadata package. Its terms are the Windows
// SDK's, so the task reads it in its own directory and keeps it out of
// every product: the tree holds only the declarations generated from it.
var Metadata = acquire.Tool{
	URL:    "https://api.nuget.org/v3-flatcontainer/microsoft.windows.sdk.win32metadata/71.0.60-preview/microsoft.windows.sdk.win32metadata.71.0.60-preview.nupkg",
	SHA256: "4ed9996a959a819b6e81b86f6a394319aec0cc4d0e54c216daef12e95694c712",
}

// files are the package's metadata in precedence order.
var files = []string{"Windows.Win32.winmd"}

// Set is one generated module: the interfaces Swift calls and those Swift
// objects implement, with the constants its callers need.
type Set struct {
	Module string
	// Summary opens the generated file.
	Summary string
	// Imports are the modules its declarations use, imported at package
	// level.
	Imports []string
	// Calls are interfaces it owns and calls, with their bases.
	Calls []string
	// Implements are interfaces Swift objects implement.
	Implements []string
	// Constants are as Catalog.Constants takes them.
	Constants []string
}

// Output is the set's checked-in path.
func (s Set) Output() string {
	return "bindings/windows/Sources/" + s.Module + "/" + s.Module + ".swift"
}

// UI owns what a window's services exchange with other applications: UI
// Automation, whose providers a window implements and whose client a test
// calls, and OLE drag and drop.
var UI = Set{
	Module: "WindowsUI",
	Summary: "UI Automation and OLE drag and drop, from Microsoft's Win32 metadata, over\n" +
		"the interfaces WinSDK and WindowsUIC import from the SDK's C headers.",
	Imports: []string{"WinSDK", "WindowsUIC", "WindowsCOM"},
	Calls: []string{
		"Windows.Win32.System.Com.IDataObject",
		"Windows.Win32.System.Com.IEnumFORMATETC",
		"Windows.Win32.UI.Accessibility.IUIAutomation",
		"Windows.Win32.UI.Accessibility.IUIAutomationElement",
		"Windows.Win32.UI.Accessibility.IUIAutomationCondition",
		"Windows.Win32.UI.Accessibility.IUIAutomationTreeWalker",
	},
	Implements: []string{
		"Windows.Win32.UI.Accessibility.IRawElementProviderSimple",
		"Windows.Win32.UI.Accessibility.IRawElementProviderFragment",
		"Windows.Win32.UI.Accessibility.IRawElementProviderFragmentRoot",
		"Windows.Win32.UI.Accessibility.IInvokeProvider",
		"Windows.Win32.UI.Accessibility.IValueProvider",
		"Windows.Win32.UI.Accessibility.IToggleProvider",
		"Windows.Win32.UI.Accessibility.IRangeValueProvider",
		"Windows.Win32.UI.Accessibility.IExpandCollapseProvider",
		"Windows.Win32.System.Ole.IDropTarget",
		"Windows.Win32.System.Ole.IDropSource",
	},
	Constants: []string{
		"Windows.Win32.Foundation.Apis.E_POINTER",
		"Windows.Win32.Foundation.Apis.E_NOINTERFACE",
		"Windows.Win32.Foundation.Apis.E_OUTOFMEMORY",
		"Windows.Win32.Foundation.Apis.DRAGDROP_S_DROP",
		"Windows.Win32.Foundation.Apis.DRAGDROP_S_CANCEL",
		"Windows.Win32.Foundation.Apis.DRAGDROP_S_USEDEFAULTCURSORS",
		"Windows.Win32.UI.Accessibility.Apis.UIA_E_ELEMENTNOTENABLED:HRESULT",
		"Windows.Win32.UI.Accessibility.Apis.UIA_E_ELEMENTNOTAVAILABLE:HRESULT",
		"Windows.Win32.UI.Accessibility.Apis.UIA_E_INVALIDOPERATION:HRESULT",
		"Windows.Win32.UI.Accessibility.CUIAutomation",
	},
}

// Sets are every generated module.
var Sets = []Set{UI}

// Outputs are the sets' checked-in paths.
func Outputs() []string {
	var outputs []string
	for _, set := range Sets {
		outputs = append(outputs, set.Output())
	}
	return outputs
}

// Generate reads the pinned metadata and writes every set. Its tree holds
// the bindings at their checkout paths.
func Generate(name string) task.Task {
	return task.Task{
		Name:    name,
		Recipe:  recipe,
		Outputs: []string{"tree"},
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
			arguments := []string{Metadata.URL, Metadata.SHA256}
			for _, set := range Sets {
				arguments = append(arguments, set.Module, set.Summary, strings.Join(set.Imports, ","),
					strings.Join(set.Calls, ","), strings.Join(set.Implements, ","), strings.Join(set.Constants, ","))
			}
			return identity.Inputs{Arguments: arguments}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			stage := filepath.Join(directory, "stage")
			err := env.Execute(ctx, []task.Action{{
				Name: name + ".bindings", Class: task.Acquire,
				Func: func(ctx context.Context, _ io.Writer) error {
					return generate(ctx, filepath.Join(directory, "metadata"), stage)
				},
			}})
			if err != nil {
				return nil, err
			}
			tree := filepath.Join(directory, "tree")
			return map[string]string{"tree": tree}, archive.Write(stage, tree)
		},
	}
}

func generate(ctx context.Context, scratch, stage string) error {
	if err := os.MkdirAll(scratch, 0755); err != nil {
		return err
	}
	nupkg := filepath.Join(scratch, "metadata.nupkg")
	if err := acquire.Download(ctx, Metadata.URL, Metadata.SHA256, nupkg); err != nil {
		return err
	}
	var opened []*winmd.Metadata
	for _, file := range files {
		path := filepath.Join(scratch, file)
		if err := extract(nupkg, file, path); err != nil {
			return err
		}
		metadata, err := winmd.Open(path)
		if err != nil {
			return fmt.Errorf("%s: %w", file, err)
		}
		opened = append(opened, metadata)
	}
	catalog, err := NewCatalog(opened...)
	if err != nil {
		return err
	}
	for _, set := range Sets {
		text, err := set.generate(catalog)
		if err != nil {
			return fmt.Errorf("%s: %w", set.Module, err)
		}
		destination := filepath.Join(stage, set.Output())
		if err := os.MkdirAll(filepath.Dir(destination), 0755); err != nil {
			return err
		}
		if err := os.WriteFile(destination, []byte(text), 0644); err != nil {
			return err
		}
	}
	return nil
}

func (s Set) generate(catalog *Catalog) (string, error) {
	calls, err := catalog.Interfaces(s.Calls)
	if err != nil {
		return "", err
	}
	implements, err := catalog.Interfaces(s.Implements)
	if err != nil {
		return "", err
	}
	constants, err := catalog.Constants(s.Constants)
	if err != nil {
		return "", err
	}
	return NewEmitter(s, calls, implements, constants).Swift()
}

// extract copies one member of a zip archive.
func extract(archivePath, member, destination string) error {
	reader, err := zip.OpenReader(archivePath)
	if err != nil {
		return err
	}
	defer reader.Close()
	file, err := reader.Open(member)
	if err != nil {
		return fmt.Errorf("%s holds no %s: %w", archivePath, member, err)
	}
	defer file.Close()
	out, err := os.Create(destination)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, file); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}
