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
	hresult := Type{Name: "HRESULT", Category: Typedef}
	guid := Type{Name: "GUID", Category: Structure}
	resource := Type{Name: "ID3D12Resource", Category: Interface}
	description := Type{Name: "D3D12_RESOURCE_DESC", Category: Structure}
	declarations := []Declaration{
		{Name: "ID3D12Object", Methods: []Method{
			{Name: "SetName", Result: hresult, Parameters: []Parameter{
				{Name: "Name", Type: Type{Name: "PWSTR", Category: Typedef, Nullable: true}, In: true, Const: true},
			}},
		}},
		{Name: "ID3D12Resource", Base: "ID3D12Object", Methods: []Method{
			{Name: "GetDesc", Result: description},
		}},
		{Name: "ID3D12Device", Base: "ID3D12Object", Methods: []Method{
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
	swift, err := NewEmitter(declarations).Swift()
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
		"GetDesc(pointer, &result)",
		// An inherited method, called through the derived table.
		"package func setName(name: PCWSTR?) throws(WindowsError) {",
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
