package webrender

import (
	"fmt"
	"os"
	"strings"
)

// Fail closed if the snapshot or framework changes an adaptation site.
type adaptation struct{ err error }

func (a *adaptation) replace(source, old, replacement string) string {
	if strings.Count(source, old) != 1 && a.err == nil {
		a.err = fmt.Errorf("expected one browser adaptation site for %q", old)
	}
	return strings.Replace(source, old, replacement, 1)
}

func Font(text, out, font string) error {
	var edits adaptation
	source, err := os.ReadFile(text + "/TextRegistry.cpp")
	if err != nil {
		return err
	}
	registry := edits.replace(string(source), "#include <fontconfig/fontconfig.h>", "#include <include/core/SkData.h>")
	registry = edits.replace(registry, "SkFontMgr_fontconfig.h", "SkFontMgr_data.h")
	registry = edits.replace(registry, `"Inter", "Cantarell"`, `"Roboto", "Cantarell"`)
	registry = edits.replace(registry, `return SkFontMgr_New_FontConfig(
      FcConfigReference(FcConfigGetCurrent()),
      SkFontScanner_Make_FreeType());`, `auto data = SkData::MakeFromFileName("`+font+`");
  #ifdef __EMSCRIPTEN__
  if (auto fallback = SkData::MakeFromFileName("/fallback.ttf")) {
    sk_sp<SkData> fonts[] = {data, fallback};
    return SkFontMgr_New_Custom_Data(fonts);
  }
  #endif
  return SkFontMgr_New_Custom_Data({&data, 1});`)
	if edits.err != nil {
		return edits.err
	}
	return os.WriteFile(out+"/TextRegistry.cpp", []byte(registry), 0644)
}

func textBackend(root, out string) error {
	var edits adaptation
	header, e := os.ReadFile(root + "/core/render-cxx/skia/include/nucleus/text/TextLayoutBuilder.hpp")
	if e != nil {
		return e
	}
	// This Swift snapshot imports libc++'s optional.value as a borrowed
	// pointer. Copy each scalar result while the C++ optional lives.
	backend, e := os.ReadFile(root + "/core/swift/Sources/NucleusTextBackend/SkiaTextLayoutBackend.swift")
	if e != nil {
		return e
	}
	source := edits.replace(string(backend), "internal import NucleusTextBackendNative", "package import NucleusSkiaGraphiteBridge")
	source = edits.replace(source, "color: Trace.Color.green) {", "color: Trace.Color.green) { () -> TextBackendLayout? in")
	for _, field := range []struct{ name, kind string }{{"created", "CreatedLayout"}, {"position", "TextPosition"}, {"caret", "TextCaret"}} {
		header = append(header, []byte("\nnamespace nucleus::text { inline bool unpack"+field.kind+"(const std::optional<"+field.kind+">& value, "+field.kind+"& out) noexcept { if (!value) return false; out = *value; return true; } }\n")...)
		indent := "        "
		if field.name == "created" {
			indent += "    "
		}
		call := "guard nucleus.text.unpack" + field.kind + "("
		source = edits.replace(source, "guard\n"+indent+"    let "+field.name+" = ", "var "+field.name+" = nucleus.text."+field.kind+"()\n"+indent+call)
		before, tail, _ := strings.Cut(source, call)
		expr, after, ok := strings.Cut(tail, ").value\n")
		if !ok {
			return fmt.Errorf("missing optional result %s", field.name)
		}
		source = before + call + expr + "), &" + field.name + ")\n" + after
	}
	if e := os.WriteFile(out+"/SkiaTextLayoutBackend.swift", []byte(source), 0644); e != nil {
		return e
	}
	if e := os.WriteFile(out+"/TextLayoutBuilder.hpp", []byte(strings.ReplaceAll(string(header), "SWIFT_ESCAPABLE SWIFT_SELF_CONTAINED", "SWIFT_SELF_CONTAINED")), 0644); e != nil {
		return e
	}
	mapping := `module NucleusTextRenderingBridge { requires cplusplus header "/repo/core/swift/Sources/NucleusTextRenderingBridge/include/NucleusTextRenderingBridge/TextRenderingBridge.hpp" export * }`
	if e := os.WriteFile(out+"/Text.modulemap", []byte(mapping), 0644); e != nil {
		return e
	}
	return edits.err
}
