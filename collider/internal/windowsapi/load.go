// Package windowsapi generates typed Swift for Windows COM interfaces from
// Microsoft's Win32 metadata. The bindings wrap what Swift's WinSDK module
// and the bindings' C modules import from the SDK's C headers. An interface
// Swift calls becomes an owner that releases its reference, whose methods
// call through the interface's table and throw a failed HRESULT, with its
// IID beside it. An interface Swift implements becomes a protocol and the
// table that calls it, filled into the headers' own vtable structure.
package windowsapi

import (
	"fmt"
	"slices"
	"strings"

	"github.com/microsoft/go-winmd/winmd"
)

// Category is what a named type is.
type Category int

const (
	Structure Category = iota
	Enumeration
	// Typedef is a native typedef the metadata models as a structure of one
	// field, such as HRESULT or HANDLE.
	Typedef
	Delegate
	Interface
)

// Type is a parameter's or result's type.
type Type struct {
	// Builtin is the Swift spelling of a primitive, or "Void".
	Builtin string
	// Name names a declared type, in the C headers' spelling.
	Name     string
	Category Category
	// Nullable marks a typedef of a pointer, which Swift imports as an
	// optional in a signature.
	Nullable bool
	// Pointee is set for a pointer.
	Pointee *Type
}

func (t Type) pointer() bool { return t.Pointee != nil }

// Parameter is one parameter of a method.
type Parameter struct {
	Name                     string
	Type                     Type
	In, Out, Optional, Const bool
	// ComOutPtr marks the output of a new interface reference.
	ComOutPtr bool
	// Array marks a parameter whose length another parameter or a constant
	// gives.
	Array bool
}

// Method is one entry of an interface's table, in table order.
type Method struct {
	Name       string
	Result     Type
	Parameters []Parameter
}

// Declaration is one COM interface.
type Declaration struct {
	Name string
	// Namespace is the metadata's, such as Windows.Win32.System.Ole.
	Namespace string
	GUID      [16]byte
	// Base names the interface this one extends, or is empty for IUnknown's
	// direct heirs.
	Base    string
	Methods []Method
}

type definition struct {
	metadata *winmd.Metadata
	index    winmd.Index
	def      winmd.TypeDef
}

// Catalog indexes the named types of a set of metadata files.
type Catalog struct {
	types      map[string]definition
	attributes map[*winmd.Metadata]map[winmd.CodedIndex[winmd.HasCustomAttribute]][]winmd.CustomAttribute
}

// NewCatalog indexes files in order: a type an earlier file defines keeps
// that definition.
func NewCatalog(files ...*winmd.Metadata) (*Catalog, error) {
	catalog := &Catalog{
		types:      map[string]definition{},
		attributes: map[*winmd.Metadata]map[winmd.CodedIndex[winmd.HasCustomAttribute]][]winmd.CustomAttribute{},
	}
	for _, file := range files {
		for index := range file.Tables.TypeDef.Indices() {
			def, err := file.Tables.TypeDef.At(index)
			if err != nil {
				return nil, err
			}
			key := def.Namespace.String() + "." + def.Name.String()
			if _, held := catalog.types[key]; !held {
				catalog.types[key] = definition{file, index, def}
			}
		}
		owned := map[winmd.CodedIndex[winmd.HasCustomAttribute]][]winmd.CustomAttribute{}
		for attribute, err := range file.Tables.CustomAttribute.All() {
			if err != nil {
				return nil, err
			}
			owned[attribute.Parent] = append(owned[attribute.Parent], attribute)
		}
		catalog.attributes[file] = owned
	}
	return catalog, nil
}

// attributeNames are the type names of the attributes on parent.
func (c *Catalog) attributeNames(file *winmd.Metadata, parent winmd.CodedIndex[winmd.HasCustomAttribute]) ([]string, error) {
	var names []string
	for _, attribute := range c.attributes[file][parent] {
		name, err := attributeName(file, attribute)
		if err != nil {
			return nil, err
		}
		names = append(names, name)
	}
	return names, nil
}

func attributeName(file *winmd.Metadata, attribute winmd.CustomAttribute) (string, error) {
	if attribute.Type.Tag != winmd.CustomAttributeType_MemberRef {
		return "", fmt.Errorf("attribute constructor in table %d", attribute.Type.Tag)
	}
	member, err := file.Tables.MemberRef.At(attribute.Type.Index)
	if err != nil {
		return "", err
	}
	switch member.Class.Tag {
	case winmd.MemberRefParent_TypeRef:
		ref, err := file.Tables.TypeRef.At(member.Class.Index)
		return ref.Name.String(), err
	case winmd.MemberRefParent_TypeDef:
		def, err := file.Tables.TypeDef.At(member.Class.Index)
		return def.Name.String(), err
	}
	return "", fmt.Errorf("attribute constructor parent in table %d", member.Class.Tag)
}

func (c *Catalog) lookup(name string) (definition, error) {
	found, ok := c.types[name]
	if !ok {
		return definition{}, fmt.Errorf("no metadata defines %s", name)
	}
	return found, nil
}

// referenced is the full name of the type a coded index names.
func referenced(file *winmd.Metadata, index winmd.CodedIndex[winmd.TypeDefOrRefOrSpec]) (string, error) {
	switch index.Tag {
	case winmd.TypeDefOrRefOrSpec_TypeDef:
		def, err := file.Tables.TypeDef.At(index.Index)
		return def.Namespace.String() + "." + def.Name.String(), err
	case winmd.TypeDefOrRefOrSpec_TypeRef:
		ref, err := file.Tables.TypeRef.At(index.Index)
		if err != nil {
			return "", err
		}
		// A nested type's reference is scoped by its enclosing type.
		if ref.ResolutionScope.Tag == winmd.ResolutionScope_TypeRef {
			outer, err := file.Tables.TypeRef.At(ref.ResolutionScope.Index)
			if err != nil {
				return "", err
			}
			return outer.Namespace.String() + "." + outer.Name.String() + "." + ref.Name.String(), nil
		}
		return ref.Namespace.String() + "." + ref.Name.String(), nil
	}
	return "", fmt.Errorf("type specification %d", index.Index)
}

func (c *Catalog) category(found definition) (Category, error) {
	if found.def.Flags.Semantics() == winmd.TypeSemantics_Interface {
		return Interface, nil
	}
	if found.def.Extends.Tag == winmd.TypeDefOrRef_Null {
		return 0, fmt.Errorf("%s extends nothing", found.def.Name)
	}
	base, err := referenced(found.metadata, winmd.CodedIndex[winmd.TypeDefOrRefOrSpec]{Index: found.def.Extends.Index, Tag: winmd.TypeDefOrRefOrSpec(found.def.Extends.Tag)})
	if err != nil {
		return 0, err
	}
	switch base {
	case "System.Enum":
		return Enumeration, nil
	case "System.MulticastDelegate":
		return Delegate, nil
	case "System.ValueType":
		names, err := c.attributeNames(found.metadata, winmd.CodedIndex[winmd.HasCustomAttribute]{Index: found.index, Tag: winmd.HasCustomAttribute_TypeDef})
		if err != nil {
			return 0, err
		}
		if slices.Contains(names, "NativeTypedefAttribute") {
			return Typedef, nil
		}
		return Structure, nil
	}
	return 0, fmt.Errorf("%s extends %s", found.def.Name, base)
}

var builtins = map[winmd.ElementType]string{
	winmd.ElementType_VOID: "Void", winmd.ElementType_BOOLEAN: "Bool", winmd.ElementType_CHAR: "UInt16",
	winmd.ElementType_I1: "Int8", winmd.ElementType_U1: "UInt8", winmd.ElementType_I2: "Int16",
	winmd.ElementType_U2: "UInt16", winmd.ElementType_I4: "Int32", winmd.ElementType_U4: "UInt32",
	winmd.ElementType_I8: "Int64", winmd.ElementType_U8: "UInt64", winmd.ElementType_R4: "Float",
	winmd.ElementType_R8: "Double",
	// Windows x64 is the one target. Its pointer-sized integers are 64-bit
	// types, which Swift imports by width.
	winmd.ElementType_I: "Int64", winmd.ElementType_U: "UInt64",
}

func (c *Catalog) resolve(file *winmd.Metadata, signature winmd.SigType) (Type, error) {
	switch signature.Kind {
	case winmd.ElementType_PTR, winmd.ElementType_BYREF:
		pointee, err := c.resolve(file, signature.Value.(winmd.SigType))
		return Type{Pointee: &pointee}, err
	case winmd.ElementType_CLASS, winmd.ElementType_VALUETYPE:
		name, err := referenced(file, signature.Value.(winmd.CodedIndex[winmd.TypeDefOrRefOrSpec]))
		if err != nil {
			return Type{}, err
		}
		if name == "System.Guid" {
			return Type{Name: "GUID", Category: Structure}, nil
		}
		found, err := c.lookup(name)
		if err != nil {
			return Type{}, err
		}
		category, err := c.category(found)
		if err != nil {
			return Type{}, err
		}
		resolved := Type{Name: found.def.Name.String(), Category: category}
		if category == Typedef {
			if resolved.Nullable, err = c.pointerTypedef(found); err != nil {
				return Type{}, err
			}
		}
		return resolved, nil
	}
	if builtin, ok := builtins[signature.Kind]; ok {
		return Type{Builtin: builtin}, nil
	}
	return Type{}, fmt.Errorf("signature element %v", signature.Kind)
}

// pointerTypedef reports whether a native typedef's one field is a pointer.
func (c *Catalog) pointerTypedef(found definition) (bool, error) {
	for index := range found.def.FieldList.All() {
		field, err := found.metadata.Tables.Field.At(index)
		if err != nil {
			return false, err
		}
		signature, err := found.metadata.FieldSignature(field.Signature)
		if err != nil {
			return false, err
		}
		return signature.Type.Kind == winmd.ElementType_PTR, nil
	}
	return false, fmt.Errorf("typedef %s has no field", found.def.Name)
}

// Interfaces declares each named interface and every interface it extends,
// bases first.
func (c *Catalog) Interfaces(names []string) ([]Declaration, error) {
	var declarations []Declaration
	declared := map[string]bool{}
	var declare func(string) error
	declare = func(name string) error {
		if declared[name] {
			return nil
		}
		declared[name] = true
		found, err := c.lookup(name)
		if err != nil {
			return err
		}
		if category, err := c.category(found); err != nil || category != Interface {
			return fmt.Errorf("%s is no interface: %v", name, err)
		}
		declaration, base, err := c.declaration(found)
		if err != nil {
			return fmt.Errorf("%s: %w", name, err)
		}
		if base != "" {
			if err := declare(base); err != nil {
				return err
			}
		}
		declarations = append(declarations, declaration)
		return nil
	}
	for _, name := range names {
		if err := declare(name); err != nil {
			return nil, err
		}
	}
	return declarations, nil
}

// unknown is the interface every other one extends, which the bindings'
// owners implement by hand.
const unknown = "Windows.Win32.System.Com.IUnknown"

func (c *Catalog) declaration(found definition) (Declaration, string, error) {
	file := found.metadata
	declaration := Declaration{Name: found.def.Name.String(), Namespace: found.def.Namespace.String()}
	guid, err := c.guid(found)
	if err != nil {
		return Declaration{}, "", err
	}
	declaration.GUID = guid
	var base string
	for implementation, err := range file.Tables.InterfaceImpl.All() {
		if err != nil {
			return Declaration{}, "", err
		}
		if implementation.Class != found.index {
			continue
		}
		name, err := referenced(file, winmd.CodedIndex[winmd.TypeDefOrRefOrSpec]{Index: implementation.Interface.Index, Tag: winmd.TypeDefOrRefOrSpec(implementation.Interface.Tag)})
		if err != nil {
			return Declaration{}, "", err
		}
		if name != unknown {
			base = name
			declaration.Base = name[strings.LastIndex(name, ".")+1:]
		}
	}
	for index := range found.def.MethodList.All() {
		method, err := c.method(file, index)
		if err != nil {
			return Declaration{}, "", err
		}
		declaration.Methods = append(declaration.Methods, method)
	}
	return declaration, base, nil
}

func (c *Catalog) guid(found definition) ([16]byte, error) {
	decoder := winmd.NewCustomAttributeDecoder(found.metadata)
	for _, attribute := range c.attributes[found.metadata][winmd.CodedIndex[winmd.HasCustomAttribute]{Index: found.index, Tag: winmd.HasCustomAttribute_TypeDef}] {
		name, err := attributeName(found.metadata, attribute)
		if err != nil || name != "GuidAttribute" {
			continue
		}
		value, err := decoder.Decode(attribute)
		if err != nil {
			return [16]byte{}, err
		}
		if len(value.FixedArguments) != 11 {
			return [16]byte{}, fmt.Errorf("GUID of %d arguments", len(value.FixedArguments))
		}
		var guid [16]byte
		data1, data2, data3 := value.FixedArguments[0].Value.(uint32), value.FixedArguments[1].Value.(uint16), value.FixedArguments[2].Value.(uint16)
		guid[0], guid[1], guid[2], guid[3] = byte(data1>>24), byte(data1>>16), byte(data1>>8), byte(data1)
		guid[4], guid[5], guid[6], guid[7] = byte(data2>>8), byte(data2), byte(data3>>8), byte(data3)
		for i := range 8 {
			guid[8+i] = value.FixedArguments[3+i].Value.(uint8)
		}
		return guid, nil
	}
	return [16]byte{}, fmt.Errorf("%s has no GUID", found.def.Name)
}

func (c *Catalog) method(file *winmd.Metadata, index winmd.Index) (Method, error) {
	def, err := file.Tables.MethodDef.At(index)
	if err != nil {
		return Method{}, err
	}
	signature, err := file.MethodDefSignature(def.Signature)
	if err != nil {
		return Method{}, err
	}
	method := Method{Name: def.Name.String()}
	if method.Result, err = c.resolve(file, signature.RetType.Type); err != nil {
		return Method{}, fmt.Errorf("%s result: %w", method.Name, err)
	}
	for parameterIndex := range def.ParamList.All() {
		row, err := file.Tables.Param.At(parameterIndex)
		if err != nil {
			return Method{}, err
		}
		if row.Sequence == 0 {
			continue
		}
		if int(row.Sequence) > len(signature.Param) {
			return Method{}, fmt.Errorf("%s parameter %d beyond its signature", method.Name, row.Sequence)
		}
		resolved, err := c.resolve(file, signature.Param[row.Sequence-1].Type)
		if err != nil {
			return Method{}, fmt.Errorf("%s.%s: %w", method.Name, row.Name, err)
		}
		attributes, err := c.attributeNames(file, winmd.CodedIndex[winmd.HasCustomAttribute]{Index: parameterIndex, Tag: winmd.HasCustomAttribute_Param})
		if err != nil {
			return Method{}, err
		}
		method.Parameters = append(method.Parameters, Parameter{
			Name: row.Name.String(), Type: resolved,
			In:        row.Flags&winmd.ParamAttributes_In != 0,
			Out:       row.Flags&winmd.ParamAttributes_Out != 0,
			Optional:  row.Flags&winmd.ParamAttributes_Optional != 0,
			Const:     slices.Contains(attributes, "ConstAttribute"),
			ComOutPtr: slices.Contains(attributes, "ComOutPtrAttribute"),
			Array:     slices.Contains(attributes, "NativeArrayInfoAttribute") || slices.Contains(attributes, "MemorySizeAttribute"),
		})
	}
	return method, nil
}

// Constant is a value the headers define in a form Swift cannot import,
// such as an HRESULT a cast defines, or a coclass's CLSID.
type Constant struct {
	// Name is the headers' spelling: E_NOINTERFACE, or CLSID_CUIAutomation
	// for the CUIAutomation coclass.
	Name string
	// Swift is the type the binding declares.
	Swift string
	// Value is an integer constant's value, and GUID a CLSID's.
	Value int64
	GUID  *[16]byte
}

// Constants resolves each name: a field of a namespace's Apis class, such as
// Windows.Win32.Foundation.Apis.E_NOINTERFACE, or a coclass, such as
// Windows.Win32.UI.Accessibility.CUIAutomation. A name may end in :Type to
// declare an integer under the type the headers use it as.
func (c *Catalog) Constants(names []string) ([]Constant, error) {
	var constants []Constant
	for _, entry := range names {
		name, as, _ := strings.Cut(entry, ":")
		constant, err := c.constant(name)
		if err != nil {
			return nil, err
		}
		if as != "" {
			constant.Swift = as
		}
		constants = append(constants, constant)
	}
	return constants, nil
}

func (c *Catalog) constant(name string) (Constant, error) {
	if found, ok := c.types[name]; ok {
		guid, err := c.guid(found)
		if err != nil {
			return Constant{}, err
		}
		return Constant{Name: "CLSID_" + found.def.Name.String(), Swift: "CLSID", GUID: &guid}, nil
	}
	cut := strings.LastIndex(name, ".")
	if cut < 0 {
		return Constant{}, fmt.Errorf("constant %s names no class", name)
	}
	owner, err := c.lookup(name[:cut])
	if err != nil {
		return Constant{}, err
	}
	file := owner.metadata
	for index := range owner.def.FieldList.All() {
		field, err := file.Tables.Field.At(index)
		if err != nil {
			return Constant{}, err
		}
		if field.Name.String() != name[cut+1:] {
			continue
		}
		signature, err := file.FieldSignature(field.Signature)
		if err != nil {
			return Constant{}, err
		}
		resolved, err := c.resolve(file, signature.Type)
		if err != nil {
			return Constant{}, fmt.Errorf("%s: %w", name, err)
		}
		swift := resolved.Builtin
		if swift == "" {
			swift = resolved.Name
		}
		for constant, err := range file.Tables.Constant.All() {
			if err != nil {
				return Constant{}, err
			}
			if constant.Parent.Tag != winmd.HasConstant_Field || constant.Parent.Index != index {
				continue
			}
			value, err := constant.DecodeValue()
			if err != nil {
				return Constant{}, fmt.Errorf("%s: %w", name, err)
			}
			integer, ok := integral(value)
			if !ok {
				return Constant{}, fmt.Errorf("%s is %T, no integer", name, value)
			}
			return Constant{Name: field.Name.String(), Swift: swift, Value: integer}, nil
		}
		return Constant{}, fmt.Errorf("%s has no value", name)
	}
	return Constant{}, fmt.Errorf("no metadata defines %s", name)
}

func integral(value any) (int64, bool) {
	switch v := value.(type) {
	case int8:
		return int64(v), true
	case uint8:
		return int64(v), true
	case int16:
		return int64(v), true
	case uint16:
		return int64(v), true
	case int32:
		return int64(v), true
	case uint32:
		return int64(v), true
	case int64:
		return v, true
	case uint64:
		return int64(v), true
	}
	return 0, false
}
