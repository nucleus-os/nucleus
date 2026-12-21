#include "WindowsHostC.h"

HINSTANCE nucleus_windows_instance(void) { return GetModuleHandleW(NULL); }

#pragma comment(lib, "uiautomationcore")
#pragma comment(lib, "oleaut32")
#pragma comment(lib, "ole32")

void nucleus_variant_empty(VARIANT *variant) { VariantInit(variant); }

void nucleus_variant_int(VARIANT *variant, int value) {
    VariantInit(variant);
    variant->vt = VT_I4;
    variant->lVal = value;
}

void nucleus_variant_bool(VARIANT *variant, BOOL value) {
    VariantInit(variant);
    variant->vt = VT_BOOL;
    variant->boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
}

BOOL nucleus_variant_string(VARIANT *variant, const wchar_t *text) {
    VariantInit(variant);
    BSTR string = SysAllocString(text);
    if (string == NULL) return FALSE;
    variant->vt = VT_BSTR;
    variant->bstrVal = string;
    return TRUE;
}

const wchar_t *nucleus_variant_string_value(const VARIANT *variant) {
    return variant->vt == VT_BSTR ? variant->bstrVal : NULL;
}

void nucleus_variant_clear(VARIANT *variant) { VariantClear(variant); }

SAFEARRAY *nucleus_int_array(const int *values, int count) {
    SAFEARRAY *array = SafeArrayCreateVector(VT_I4, 0, (ULONG)count);
    if (array == NULL) return NULL;
    for (LONG index = 0; index < count; index++) {
        if (FAILED(SafeArrayPutElement(array, &index, (void *)&values[index]))) {
            SafeArrayDestroy(array);
            return NULL;
        }
    }
    return array;
}
