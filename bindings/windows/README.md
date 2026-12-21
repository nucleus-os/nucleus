# Windows bindings

Swift bindings to Windows COM interfaces, generated from Microsoft's Win32
metadata over the C interfaces that Swift's `WinSDK` module imports from
the Windows SDK headers.

- `WindowsCOM` is written by hand and shared by every set:
  `ComInterface`, `WindowsError`, `check` and `query` for interfaces Swift
  calls, and `ComTable`, `ComObject` and `ComIdentity` for interfaces
  Swift implements.
- `WindowsGraphics` holds Direct3D 12 and DXGI, which `GPUD3D12` calls.
- `WindowsUI` holds what the Windows host calls and implements: OLE data
  objects and drag and drop, and UI Automation's client and providers.
  `Variant.swift` beside it is written by hand: the `VARIANT` and
  `SAFEARRAY` values UI Automation passes. `WindowsUIC` imports the UI
  Automation headers, which `WinSDK` leaves out, and links their
  libraries.

## Interfaces Swift calls

- Each interface has a `~Copyable` owner, such as `D3D12.Device` or
  `UIA.Automation`. An owner holds one reference, releases it when it
  goes, and lends its interface pointer as `pointer` or `raw`.
  `init(owning:)` adopts a reference; `init(retaining:)` takes a new one.
- A method that returns a failed `HRESULT` throws `WindowsError`. One
  with no other result returns the success code, which callers may ignore:
  `Present` answers `DXGI_STATUS_OCCLUDED` when nothing of the window
  shows.
- A method that makes an interface of the caller's choosing is generic
  over the owner it returns. One that makes a declared interface returns
  that owner.
- A structure the call only reads is passed by value. A required interface
  the bindings declare is borrowed from its owner.
- Inherited methods sit on each derived owner and call through its table.

## Interfaces Swift implements

- Each interface has a protocol, such as `OLE.DropTargetImplementation`,
  whose methods take exactly what the table passes and return the
  `HRESULT`, and a table, such as `OLE.dropTargetTable`, built from the
  headers' vtable structure.
- A class implements any number of them. Its `ComIdentity` holds one slot
  per table, and `interface(_:)` hands COM a slot that holds a reference
  to the object. `IUnknown` is shared: `QueryInterface` answers for every
  table the object implements, and `answers(_:)` can withhold one.
- A method that two of a set's implemented interfaces share takes its
  interface's name, as `valueProvider_get_Value` does.
- A `BOOL` parameter arrives as `Bool`, and a `BOOL` out parameter as an
  `Int32` pointer, since modules that import C++ spell `BOOL` otherwise.
- COM may call from any thread, so implementations are nonisolated.

Every pointer a method takes or returns is still unsafe, so callers mark
those calls `unsafe`.

## Constants

Constants the headers define through casts, which Swift cannot import,
such as `E_NOINTERFACE`, `UIA_E_ELEMENTNOTENABLED` and
`CLSID_CUIAutomation`, are generated under their header names.

## Regenerating the bindings

The generated `WindowsGraphics.swift` and `WindowsUI.swift` are committed.
The Linux role regenerates them. Collider fetches the pinned metadata
package by digest, reads it and leaves it out of the repository and the
product store.

```sh
collider generate windows
```

`windows.generated-check` proves the committed files match. Each set's
interfaces and constants live in
[`collider/internal/windowsapi`](../../collider/internal/windowsapi/task.go),
which also names the few places where the metadata and the headers
disagree. A compile against the headers checks each of those entries.
