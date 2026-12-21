package windowsapi

import (
	"archive/zip"
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/microsoft/go-winmd/winmd"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/windowsapi"

// Metadata is Microsoft's Win32 metadata package. Its terms are the Windows
// SDK's, so the task reads it in its own directory and keeps it out of
// every product: the tree holds only the declarations generated from it.
var Metadata = acquire.Tool{
	URL:    "https://api.nuget.org/v3-flatcontainer/microsoft.windows.sdk.win32metadata/71.0.60-preview/microsoft.windows.sdk.win32metadata.71.0.60-preview.nupkg",
	SHA256: "4ed9996a959a819b6e81b86f6a394319aec0cc4d0e54c216daef12e95694c712",
}

// files are the package's metadata in precedence order. The D3D12 baseline
// matches the Windows SDK's headers, which WinSDK imports, and so takes the
// place of the Direct3D 12 types the general file also defines.
var files = []string{"Microsoft.Direct3D.D3D12.winmd", "Windows.Win32.winmd"}

// Bindings is the checked-in path of the generated owners.
const Bindings = "bindings/windows/Sources/WindowsGraphics/WindowsGraphics.swift"

// Interfaces are the interfaces the bindings own, with their bases.
var Interfaces = []string{
	"Windows.Win32.Graphics.Direct3D12.ID3D12Debug",
	"Windows.Win32.Graphics.Direct3D12.ID3D12InfoQueue",
	"Windows.Win32.Graphics.Direct3D12.ID3D12Device",
	// RemoveDevice, which removes a device as a driver reset would.
	"Windows.Win32.Graphics.Direct3D12.ID3D12Device5",
	"Windows.Win32.Graphics.Direct3D12.ID3D12CommandQueue",
	"Windows.Win32.Graphics.Direct3D12.ID3D12CommandAllocator",
	"Windows.Win32.Graphics.Direct3D12.ID3D12GraphicsCommandList",
	"Windows.Win32.Graphics.Direct3D12.ID3D12Fence",
	"Windows.Win32.Graphics.Direct3D12.ID3D12Resource",
	"Windows.Win32.Graphics.Direct3D12.ID3D12DescriptorHeap",
	"Windows.Win32.Graphics.Direct3D12.ID3D12RootSignature",
	"Windows.Win32.Graphics.Direct3D12.ID3D12PipelineState",
	"Windows.Win32.Graphics.Direct3D12.ID3D12QueryHeap",
	"Windows.Win32.Graphics.Direct3D.ID3DBlob",
	"Windows.Win32.Graphics.Dxgi.IDXGIFactory6",
	"Windows.Win32.Graphics.Dxgi.IDXGIAdapter4",
	"Windows.Win32.Graphics.Dxgi.IDXGISwapChain4",
}

// Generate reads the pinned metadata and writes the owners of Interfaces.
// Its tree holds the bindings at their checkout path.
func Generate(name string) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.Linux,
		Recipe:  recipe,
		Outputs: []string{"tree"},
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Arguments: append([]string{Metadata.URL, Metadata.SHA256}, Interfaces...)}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			stage := filepath.Join(directory, "stage")
			err := env.Execute(ctx, []task.Action{{
				Name: name + ".bindings", Class: task.Acquire,
				Func: func(ctx context.Context, _ io.Writer) error {
					return generate(ctx, filepath.Join(directory, "metadata"), filepath.Join(stage, Bindings))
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

func generate(ctx context.Context, scratch, destination string) error {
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
	declarations, err := catalog.Interfaces(Interfaces)
	if err != nil {
		return err
	}
	text, err := NewEmitter(declarations).Swift()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(destination), 0755); err != nil {
		return err
	}
	return os.WriteFile(destination, []byte(text), 0644)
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
