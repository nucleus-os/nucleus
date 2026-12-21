#include "WindowsHostC.h"

#include <string.h>

HINSTANCE nucleus_windows_instance(void) { return GetModuleHandleW(NULL); }

#pragma comment(lib, "uiautomationcore")
#pragma comment(lib, "oleaut32")
#pragma comment(lib, "ole32")

HRESULT nucleus_register_drop_target(HWND window, void *target) {
    return RegisterDragDrop(window, (IDropTarget *)target);
}

void nucleus_revoke_drop_target(HWND window) { RevokeDragDrop(window); }

int nucleus_data_formats(void *data, UINT *formats, int capacity) {
    IDataObject *object = (IDataObject *)data;
    IEnumFORMATETC *formatsOffered = NULL;
    if (FAILED(object->lpVtbl->EnumFormatEtc(object, DATADIR_GET, &formatsOffered)) || formatsOffered == NULL)
        return 0;
    int count = 0;
    FORMATETC format;
    while (formatsOffered->lpVtbl->Next(formatsOffered, 1, &format, NULL) == S_OK) {
        if (format.ptd != NULL) CoTaskMemFree(format.ptd);
        if (!(format.tymed & TYMED_HGLOBAL) || format.dwAspect != DVASPECT_CONTENT) continue;
        if (count < capacity) formats[count] = format.cfFormat;
        count++;
    }
    formatsOffered->lpVtbl->Release(formatsOffered);
    return count;
}

void *nucleus_data_read(void *data, UINT format, SIZE_T *size) {
    IDataObject *object = (IDataObject *)data;
    FORMATETC request = {(CLIPFORMAT)format, NULL, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
    STGMEDIUM medium;
    *size = 0;
    if (FAILED(object->lpVtbl->GetData(object, &request, &medium))) return NULL;
    void *copy = NULL;
    if (medium.tymed == TYMED_HGLOBAL) {
        SIZE_T length = GlobalSize(medium.hGlobal);
        const void *bytes = GlobalLock(medium.hGlobal);
        if (bytes != NULL) {
            copy = HeapAlloc(GetProcessHeap(), 0, length > 0 ? length : 1);
            if (copy != NULL) {
                memcpy(copy, bytes, length);
                *size = length;
            }
            GlobalUnlock(medium.hGlobal);
        }
    }
    ReleaseStgMedium(&medium);
    return copy;
}

void nucleus_data_free(void *bytes) { HeapFree(GetProcessHeap(), 0, bytes); }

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
