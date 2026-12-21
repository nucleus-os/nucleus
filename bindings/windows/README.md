# Windows graphics bindings

`WindowsGraphics` owns Direct3D 12 and DXGI interfaces from Swift. It is
generated from Microsoft's Win32 metadata over the C interfaces that
Swift's `WinSDK` module imports from the Windows SDK headers.

- Each interface has a `~Copyable` owner, such as `D3D12.Device` or
  `DXGI.SwapChain4`. An owner holds one reference, releases it when it
  goes, and lends its interface pointer as `pointer` or `raw`.
- A method that returns a failed `HRESULT` throws `WindowsError`.
- A method that makes an interface of the caller's choosing is generic
  over the owner it returns. One that makes a declared interface returns
  that owner.
- A structure the call only reads is passed by value. A required interface
  the bindings declare is borrowed from its owner.
- Inherited methods sit on each derived owner and call through its table.
- `COM.swift` is written by hand: the `ComInterface` protocol,
  `WindowsError`, `check` and `query`.

Every pointer a method takes or returns is still unsafe, so callers mark
those calls `unsafe`. `GPUD3D12` keeps them inside the backend.

## Regenerating the bindings

The generated `Sources/WindowsGraphics/WindowsGraphics.swift` is committed.
The Linux role regenerates it. Collider fetches the pinned metadata package
by digest, reads it and leaves it out of the repository and the product
store.

```sh
collider generate windows
```

`windows.generated-check` proves the committed file matches. The interface
list lives in [`collider/internal/windowsapi`](../../collider/internal/windowsapi/task.go),
which also names the few places where the metadata and the headers
disagree. A compile against the headers checks each of those entries.
