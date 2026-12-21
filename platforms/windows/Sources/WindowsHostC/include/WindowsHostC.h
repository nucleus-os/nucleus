// What the Windows host reads of Dispatch and of UI Automation. The main
// queue signals an event when work arrives for the main thread, and the
// thread that owns the loop runs that work. Dispatch exports both for a run
// loop that is not its own, as Foundation's is. UI Automation's interfaces
// and the VARIANTs and SAFEARRAYs it passes come from the SDK's header,
// which the WinSDK module leaves out.
#ifndef WINDOWS_HOST_C_H
#define WINDOWS_HOST_C_H

#include <windows.h>
#if __has_feature(modules)
// UI Automation's headers are no module of their own, so they read the
// whole Windows SDK module rather than only what windows.h imports.
#pragma clang module import WinSDK
#endif
// Swift reaches COM objects through their vtables, which the SDK declares
// as C structs only for C-style interfaces.
#define CINTERFACE
#include <UIAutomation.h>
#undef CINTERFACE

#ifdef __cplusplus
extern "C" {
#endif

/// The event the main queue signals when it holds work.
HANDLE _dispatch_get_main_queue_handle_4CF(void);

/// Run the work the main queue holds.
void _dispatch_main_queue_callback_4CF(void *message);

/// The program's own module, which registers its window class.
HINSTANCE nucleus_windows_instance(void);

/// One COM interface of an object a Swift class implements: the interface
/// pointer is this slot's address, so its first word is the vtable and its
/// second the object that answers.
typedef struct {
    const void *vtable;
    void *owner;
} NucleusComSlot;

/// `IDropTarget`'s vtable, which the SDK declares to Swift only as a C++
/// class. The interface ID arrives as the pointer the ABI passes.
typedef struct {
    HRESULT(STDMETHODCALLTYPE *QueryInterface)(void *self, const IID *identifier, void **out);
    ULONG(STDMETHODCALLTYPE *AddRef)(void *self);
    ULONG(STDMETHODCALLTYPE *Release)(void *self);
    HRESULT(STDMETHODCALLTYPE *DragEnter)(void *self, void *data, DWORD keys, POINTL point, DWORD *effect);
    HRESULT(STDMETHODCALLTYPE *DragOver)(void *self, DWORD keys, POINTL point, DWORD *effect);
    HRESULT(STDMETHODCALLTYPE *DragLeave)(void *self);
    HRESULT(STDMETHODCALLTYPE *Drop)(void *self, void *data, DWORD keys, POINTL point, DWORD *effect);
} NucleusDropTargetVtbl;

/// Register a window's drop target, an `IDropTarget` whose vtable is a
/// `NucleusDropTargetVtbl`. The thread must have initialized OLE.
HRESULT nucleus_register_drop_target(HWND window, void *target);
void nucleus_revoke_drop_target(HWND window);

/// The clipboard formats an `IDataObject` offers in global memory: up to
/// `capacity` of them, and the count it offers.
int nucleus_data_formats(void *data, UINT *formats, int capacity);
/// A copy of what an `IDataObject` holds in `format`, or NULL; free it with
/// `nucleus_data_free`.
void *nucleus_data_read(void *data, UINT format, SIZE_T *size);
void nucleus_data_free(void *bytes);

/// Fill a VARIANT, which UI Automation passes property values in.
void nucleus_variant_empty(VARIANT *variant);
void nucleus_variant_int(VARIANT *variant, int value);
void nucleus_variant_bool(VARIANT *variant, BOOL value);
/// Returns FALSE when the string could not be allocated.
BOOL nucleus_variant_string(VARIANT *variant, const wchar_t *text);
/// The string a VARIANT holds, or NULL when it holds none.
const wchar_t *nucleus_variant_string_value(const VARIANT *variant);
void nucleus_variant_clear(VARIANT *variant);

/// A SAFEARRAY of 32-bit integers, as a runtime ID; NULL when it could not
/// be allocated.
SAFEARRAY *nucleus_int_array(const int *values, int count);

#ifdef __cplusplus
}
#endif

#endif
