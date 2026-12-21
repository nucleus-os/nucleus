package windowsapi

import (
	"strings"
	"testing"
)

func pointer(to Type) Type { return Type{Pointee: &to} }

// The emitted owners follow the C headers' calling rules: a failed HRESULT
// throws, a new reference becomes the result, a structure result comes back
// through a pointer after the interface, and inherited methods call
// through the derived interface's table.
func TestSwiftFollowsTheHeadersCallingRules(t *testing.T) {
	const d3d12 = "Windows.Win32.Graphics.Direct3D12"
	hresult := Type{Name: "HRESULT", Category: Typedef}
	guid := Type{Name: "GUID", Category: Structure}
	resource := Type{Name: "ID3D12Resource", Category: Interface}
	description := Type{Name: "D3D12_RESOURCE_DESC", Category: Structure}
	declarations := []Declaration{
		{Name: "ID3D12Object", Namespace: d3d12, Methods: []Method{
			{Name: "SetName", Result: hresult, Parameters: []Parameter{
				{Name: "Name", Type: Type{Name: "PWSTR", Category: Typedef, Nullable: true}, In: true, Const: true},
			}},
		}},
		{Name: "ID3D12Resource", Namespace: d3d12, Base: "ID3D12Object", Methods: []Method{
			{Name: "GetDesc", Result: description},
		}},
		{Name: "ID3D12Device", Namespace: d3d12, Base: "ID3D12Object", Methods: []Method{
			{Name: "CreateCommittedResource", Result: hresult, Parameters: []Parameter{
				{Name: "pDesc", Type: pointer(description), In: true, Const: true},
				{Name: "riidResource", Type: pointer(guid), In: true, Const: true},
				{Name: "ppvResource", Type: pointer(pointer(Type{Builtin: "Void"})), Out: true, ComOutPtr: true},
			}},
			{Name: "OpenResource", Result: hresult, Parameters: []Parameter{
				{Name: "ppResource", Type: pointer(resource), Out: true, ComOutPtr: true},
			}},
			{Name: "Placed", Result: Type{Builtin: "Void"}, Parameters: []Parameter{
				{Name: "pResource", Type: resource, In: true},
				{Name: "Resource", Type: Type{Builtin: "UInt32"}, In: true},
				{Name: "ppResource", Type: Type{Builtin: "UInt32"}, In: true},
				{Name: "Enabled", Type: Type{Name: "BOOL", Category: Typedef}, In: true},
				{Name: "Flags", Type: Type{Name: "DXGI_PRESENT", Category: Enumeration}, In: true},
			}},
		}},
	}
	swift, err := NewEmitter(Set{Module: "Bindings", Imports: []string{"WinSDK"}}, declarations, nil, nil).Swift()
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		// A new reference of the caller's choosing.
		"package func createCommittedResource<Result: ComInterface & ~Copyable>(desc: D3D12_RESOURCE_DESC) throws(WindowsError) -> Result {",
		"CreateCommittedResource(pointer, desc, &iid, &created)",
		// A new reference of a declared interface.
		"package func openResource() throws(WindowsError) -> D3D12.Resource {",
		// The structure result follows the interface.
		"package func getDesc() -> D3D12_RESOURCE_DESC {",
		// A lent pointer gains a reference of the owner's own.
		"package init(retaining raw: UnsafeMutableRawPointer) {",
		"GetDesc(pointer, &result)",
		// An inherited method, called through the derived table, that
		// returns how it succeeded.
		"@discardableResult\n        package func setName(name: PCWSTR?) throws(WindowsError) -> HRESULT {",
		"            return status\n",
		// A label taken keeps the parameter's prefix, or gains a number
		// when it has none; BOOL is WinSDK's own type; a #define group
		// passes as UINT.
		"package func placed(resource: borrowing D3D12.Resource, resource2: UInt32, ppResource: UInt32, enabled: WindowsBool, flags: UInt32) {",
		"Placed(pointer, resource.pointer, resource2, ppResource, enabled, flags)",
	} {
		if !strings.Contains(swift, want) {
			t.Errorf("missing %q in:\n%s", want, swift)
		}
	}
}

// An implemented interface becomes a protocol over the parameters its table
// passes, and the headers' vtable filled with closures that find the object
// behind the interface pointer and call it; constants keep the headers'
// names and an HRESULT's bit pattern.
func TestSwiftImplementsThroughTheHeadersTable(t *testing.T) {
	hresult := Type{Name: "HRESULT", Category: Typedef}
	declarations := []Declaration{{
		Name: "IDropTarget", Namespace: "Windows.Win32.System.Ole", GUID: [16]byte{0, 0, 1, 0x22, 0, 0, 0, 0, 0xC0, 0, 0, 0, 0, 0, 0, 0x46},
		Methods: []Method{
			{Name: "DragOver", Result: hresult, Parameters: []Parameter{
				{Name: "grfKeyState", Type: Type{Builtin: "UInt32"}, In: true},
				{Name: "pdwEffect", Type: pointer(Type{Builtin: "UInt32"}), In: true, Out: true},
			}},
			{Name: "DragLeave", Result: hresult},
		},
	}}
	constants := []Constant{
		{Name: "E_NOINTERFACE", Swift: "HRESULT", Value: -2147467262},
		{Name: "UIA_E_ELEMENTNOTENABLED", Swift: "HRESULT", Value: 0x80040200},
		{Name: "DRAGDROP_S_DROP", Swift: "HRESULT", Value: 0x40100},
		{Name: "CLSID_CUIAutomation", Swift: "CLSID", GUID: &[16]byte{0xff, 0x48, 0xdb, 0xa4}},
	}
	swift, err := NewEmitter(Set{Module: "Bindings"}, nil, declarations, constants).Swift()
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		"package protocol DropTargetImplementation: ComObject {",
		"func dragOver(grfKeyState: UInt32, pdwEffect: UnsafeMutablePointer<UInt32>?) -> HRESULT",
		"func dragLeave() -> HRESULT",
		"package static let dropTargetTable = unsafe ComTable(",
		"ComTable.unknown,",
		"GUID(Data1: 0x00000122, Data2: 0x0000, Data3: 0x0000, Data4: (0xc0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46)),",
		"vtable: IDropTargetVtbl(",
		"QueryInterface: { unsafe ComIdentity.queryInterface($0, $1, $2) },",
		"DragOver: { this, p1, p2 in unsafe ComIdentity.object(this, as: (any OLE.DropTargetImplementation).self).dragOver(grfKeyState: p1, pdwEffect: p2) },",
		"DragLeave: { this in unsafe ComIdentity.object(this, as: (any OLE.DropTargetImplementation).self).dragLeave() }))",
		"package let E_NOINTERFACE: HRESULT = HRESULT(bitPattern: 0x80004002)",
		"package let UIA_E_ELEMENTNOTENABLED: HRESULT = HRESULT(bitPattern: 0x80040200)",
		"package let DRAGDROP_S_DROP: HRESULT = 0x00040100",
		"package let CLSID_CUIAutomation = GUID(Data1: 0xff48dba4,",
	} {
		if !strings.Contains(swift, want) {
			t.Errorf("missing %q in:\n%s", want, swift)
		}
	}
}
