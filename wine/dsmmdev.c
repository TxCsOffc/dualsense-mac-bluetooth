// dsmmdev.dll: Windows' audio device enumerator, as Wine provides it, plus one thing Wine leaves out: the
// DualSense's sound devices carry the same container ID as the pad's HID device. Windows games use that ID to
// find the pad's speaker and haptics; without it they find no sound device for the pad.
//
// It wraps the real mmdevapi.dll and changes nothing else. wine/link-bottle.sh points the enumerator's COM class
// at it. Set DSMMDEV_LOG=1 to log to C:\dsmmdev.txt.
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <initguid.h>
#include <setupapi.h>
#include <devpkey.h>
#include <hidclass.h>
#include <mmdeviceapi.h>
#include <functiondiscoverykeys_devpkey.h>
#include <stdio.h>

static void note(const char *fmt, ...) {
    static int on = -1;
    if (on < 0) { char v[8] = ""; on = GetEnvironmentVariableA("DSMMDEV_LOG", v, sizeof v) && v[0] == '1'; }
    if (!on) return;
    FILE *f = fopen("C:\\dsmmdev.txt", "a");
    if (!f) return;
    va_list a;
    va_start(a, fmt); vfprintf(f, fmt, a); va_end(a);
    fclose(f);
}

// ---------------------------------------------------------------- the pad's container ID

static BOOL pad_container(GUID *out) {
    static GUID cached;
    static LONG state;                       // 0 not looked, 1 found, 2 none
    if (state == 1) { *out = cached; return TRUE; }
    HDEVINFO set = SetupDiGetClassDevsW(&GUID_DEVINTERFACE_HID, NULL, NULL, DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);
    if (set == INVALID_HANDLE_VALUE) return FALSE;
    SP_DEVINFO_DATA dev = {sizeof dev};
    BOOL found = FALSE, raw = FALSE;
    for (DWORD i = 0; SetupDiEnumDeviceInfo(set, i, &dev); i++) {
        WCHAR id[512];
        if (!SetupDiGetDeviceInstanceIdW(set, &dev, id, ARRAYSIZE(id), NULL)) continue;
        _wcsupr(id);
        if (!wcsstr(id, L"VID_054C&PID_0CE6") && !wcsstr(id, L"VID_054C&PID_0DF2")) continue;
        BOOL copy = wcsstr(id, L"&IG_") || wcsstr(id, L"&XI_");   // Wine's XInput-style copies
        if (found && (raw || copy)) continue;
        DEVPROPTYPE type;
        GUID g;
        if (SetupDiGetDevicePropertyW(set, &dev, &DEVPKEY_Device_ContainerId, &type, (BYTE *)&g, sizeof g, NULL, 0)
            && type == DEVPROP_TYPE_GUID) {
            cached = g; found = TRUE; raw = !copy;
            note("pad %ls, container {%08lX-...}\n", id, g.Data1);
        }
    }
    SetupDiDestroyDeviceInfoList(set);
    if (!found) return FALSE;      // look again next time: the pad may connect later
    state = 1;
    *out = cached;
    return TRUE;
}

static BOOL is_dualsense(IPropertyStore *ps) {
    BOOL yes = FALSE;
    const PROPERTYKEY *keys[] = {&PKEY_Device_FriendlyName, &PKEY_Device_DeviceDesc, (const PROPERTYKEY *)&DEVPKEY_Device_InstanceId};
    for (int i = 0; i < 3 && !yes; i++) {
        PROPVARIANT v;
        PropVariantInit(&v);
        if (SUCCEEDED(IPropertyStore_GetValue(ps, keys[i], &v)) && v.vt == VT_LPWSTR && v.pwszVal)
            yes = wcsstr(v.pwszVal, L"DualSense") || wcsstr(v.pwszVal, L"VID_054C&PID_0CE6") || wcsstr(v.pwszVal, L"VID_054C&PID_0DF2");
        PropVariantClear(&v);
    }
    // The endpoint's own device path, as winecoreaudio sets it for a wired pad.
    const PROPERTYKEY path = {{0x78C34FC8, 0x104A, 0x4ACA, {0x9E, 0xA4, 0x52, 0x4D, 0x52, 0x99, 0x6E, 0x57}}, 256};
    PROPVARIANT v;
    PropVariantInit(&v);
    if (!yes && SUCCEEDED(IPropertyStore_GetValue(ps, &path, &v)) && v.vt == VT_LPWSTR && v.pwszVal)
        yes = wcsstr(v.pwszVal, L"VID_054C&PID_0CE6") || wcsstr(v.pwszVal, L"VID_054C&PID_0DF2");
    PropVariantClear(&v);
    return yes;
}

// ---------------------------------------------------------------- wrappers

#define WRAP_UNKNOWN(Type, Iface, field)                                                                        \
    static ULONG STDMETHODCALLTYPE Type##_AddRef(Iface *i) { return InterlockedIncrement(&((Type *)i)->ref); }  \
    static ULONG STDMETHODCALLTYPE Type##_Release(Iface *i) {                                                   \
        Type *t = (Type *)i;                                                                                    \
        ULONG r = InterlockedDecrement(&t->ref);                                                                \
        if (!r) { field##_Release(t->real); HeapFree(GetProcessHeap(), 0, t); }                                  \
        return r;                                                                                               \
    }

// IPropertyStore
typedef struct { IPropertyStore iface; LONG ref; IPropertyStore *real; BOOL pad; } Store;
WRAP_UNKNOWN(Store, IPropertyStore, IPropertyStore)
static HRESULT STDMETHODCALLTYPE Store_QueryInterface(IPropertyStore *i, REFIID riid, void **out) {
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &IID_IPropertyStore)) { *out = i; Store_AddRef(i); return S_OK; }
    return IPropertyStore_QueryInterface(((Store *)i)->real, riid, out);
}
static HRESULT STDMETHODCALLTYPE Store_GetCount(IPropertyStore *i, DWORD *n) { return IPropertyStore_GetCount(((Store *)i)->real, n); }
static HRESULT STDMETHODCALLTYPE Store_GetAt(IPropertyStore *i, DWORD k, PROPERTYKEY *key) { return IPropertyStore_GetAt(((Store *)i)->real, k, key); }
static HRESULT STDMETHODCALLTYPE Store_GetValue(IPropertyStore *i, REFPROPERTYKEY key, PROPVARIANT *v) {
    Store *s = (Store *)i;
    GUID g;
    if (s->pad && IsEqualGUID(&key->fmtid, &DEVPKEY_Device_ContainerId.fmtid) && key->pid == DEVPKEY_Device_ContainerId.pid && pad_container(&g)) {
        PropVariantInit(v);
        v->vt = VT_CLSID;
        v->puuid = CoTaskMemAlloc(sizeof(GUID));
        if (!v->puuid) return E_OUTOFMEMORY;
        *v->puuid = g;
        note("container asked for a DualSense sound device: given\n");
        return S_OK;
    }
    return IPropertyStore_GetValue(s->real, key, v);
}
static HRESULT STDMETHODCALLTYPE Store_SetValue(IPropertyStore *i, REFPROPERTYKEY key, REFPROPVARIANT v) { return IPropertyStore_SetValue(((Store *)i)->real, key, v); }
static HRESULT STDMETHODCALLTYPE Store_Commit(IPropertyStore *i) { return IPropertyStore_Commit(((Store *)i)->real); }
static IPropertyStoreVtbl store_vtbl = {Store_QueryInterface, Store_AddRef, Store_Release, Store_GetCount, Store_GetAt, Store_GetValue, Store_SetValue, Store_Commit};

// IMMDevice
typedef struct { IMMDevice iface; LONG ref; IMMDevice *real; } Device;
WRAP_UNKNOWN(Device, IMMDevice, IMMDevice)
static HRESULT STDMETHODCALLTYPE Device_QueryInterface(IMMDevice *i, REFIID riid, void **out) {
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &IID_IMMDevice)) { *out = i; Device_AddRef(i); return S_OK; }
    return IMMDevice_QueryInterface(((Device *)i)->real, riid, out);
}
static HRESULT STDMETHODCALLTYPE Device_Activate(IMMDevice *i, REFIID riid, DWORD ctx, PROPVARIANT *p, void **out) {
    return IMMDevice_Activate(((Device *)i)->real, riid, ctx, p, out);
}
static HRESULT STDMETHODCALLTYPE Device_OpenPropertyStore(IMMDevice *i, DWORD access, IPropertyStore **out) {
    IPropertyStore *real;
    HRESULT hr = IMMDevice_OpenPropertyStore(((Device *)i)->real, access, &real);
    if (FAILED(hr)) return hr;
    Store *s = HeapAlloc(GetProcessHeap(), 0, sizeof *s);
    if (!s) { *out = real; return hr; }
    s->iface.lpVtbl = &store_vtbl; s->ref = 1; s->real = real; s->pad = is_dualsense(real);
    *out = &s->iface;
    return hr;
}
static HRESULT STDMETHODCALLTYPE Device_GetId(IMMDevice *i, LPWSTR *id) { return IMMDevice_GetId(((Device *)i)->real, id); }
static HRESULT STDMETHODCALLTYPE Device_GetState(IMMDevice *i, DWORD *st) { return IMMDevice_GetState(((Device *)i)->real, st); }
static IMMDeviceVtbl device_vtbl = {Device_QueryInterface, Device_AddRef, Device_Release, Device_Activate, Device_OpenPropertyStore, Device_GetId, Device_GetState};

static IMMDevice *wrap_device(IMMDevice *real) {
    if (!real) return NULL;
    Device *d = HeapAlloc(GetProcessHeap(), 0, sizeof *d);
    if (!d) return real;
    d->iface.lpVtbl = &device_vtbl; d->ref = 1; d->real = real;
    return &d->iface;
}

// IMMDeviceCollection
typedef struct { IMMDeviceCollection iface; LONG ref; IMMDeviceCollection *real; } Collection;
WRAP_UNKNOWN(Collection, IMMDeviceCollection, IMMDeviceCollection)
static HRESULT STDMETHODCALLTYPE Collection_QueryInterface(IMMDeviceCollection *i, REFIID riid, void **out) {
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &IID_IMMDeviceCollection)) { *out = i; Collection_AddRef(i); return S_OK; }
    return IMMDeviceCollection_QueryInterface(((Collection *)i)->real, riid, out);
}
static HRESULT STDMETHODCALLTYPE Collection_GetCount(IMMDeviceCollection *i, UINT *n) { return IMMDeviceCollection_GetCount(((Collection *)i)->real, n); }
static HRESULT STDMETHODCALLTYPE Collection_Item(IMMDeviceCollection *i, UINT k, IMMDevice **out) {
    IMMDevice *real;
    HRESULT hr = IMMDeviceCollection_Item(((Collection *)i)->real, k, &real);
    *out = SUCCEEDED(hr) ? wrap_device(real) : NULL;
    return hr;
}
static IMMDeviceCollectionVtbl collection_vtbl = {Collection_QueryInterface, Collection_AddRef, Collection_Release, Collection_GetCount, Collection_Item};

// IMMDeviceEnumerator
typedef struct { IMMDeviceEnumerator iface; LONG ref; IMMDeviceEnumerator *real; } Enumerator;
WRAP_UNKNOWN(Enumerator, IMMDeviceEnumerator, IMMDeviceEnumerator)
static HRESULT STDMETHODCALLTYPE Enumerator_QueryInterface(IMMDeviceEnumerator *i, REFIID riid, void **out) {
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &IID_IMMDeviceEnumerator)) { *out = i; Enumerator_AddRef(i); return S_OK; }
    return IMMDeviceEnumerator_QueryInterface(((Enumerator *)i)->real, riid, out);
}
static HRESULT STDMETHODCALLTYPE Enumerator_EnumAudioEndpoints(IMMDeviceEnumerator *i, EDataFlow flow, DWORD mask, IMMDeviceCollection **out) {
    IMMDeviceCollection *real;
    HRESULT hr = IMMDeviceEnumerator_EnumAudioEndpoints(((Enumerator *)i)->real, flow, mask, &real);
    if (FAILED(hr)) return hr;
    Collection *c = HeapAlloc(GetProcessHeap(), 0, sizeof *c);
    if (!c) { *out = real; return hr; }
    c->iface.lpVtbl = &collection_vtbl; c->ref = 1; c->real = real;
    *out = &c->iface;
    return hr;
}
static HRESULT STDMETHODCALLTYPE Enumerator_GetDefaultAudioEndpoint(IMMDeviceEnumerator *i, EDataFlow flow, ERole role, IMMDevice **out) {
    IMMDevice *real;
    HRESULT hr = IMMDeviceEnumerator_GetDefaultAudioEndpoint(((Enumerator *)i)->real, flow, role, &real);
    *out = SUCCEEDED(hr) ? wrap_device(real) : NULL;
    return hr;
}
static HRESULT STDMETHODCALLTYPE Enumerator_GetDevice(IMMDeviceEnumerator *i, LPCWSTR id, IMMDevice **out) {
    IMMDevice *real;
    HRESULT hr = IMMDeviceEnumerator_GetDevice(((Enumerator *)i)->real, id, &real);
    *out = SUCCEEDED(hr) ? wrap_device(real) : NULL;
    return hr;
}
static HRESULT STDMETHODCALLTYPE Enumerator_Register(IMMDeviceEnumerator *i, IMMNotificationClient *c) { return IMMDeviceEnumerator_RegisterEndpointNotificationCallback(((Enumerator *)i)->real, c); }
static HRESULT STDMETHODCALLTYPE Enumerator_Unregister(IMMDeviceEnumerator *i, IMMNotificationClient *c) { return IMMDeviceEnumerator_UnregisterEndpointNotificationCallback(((Enumerator *)i)->real, c); }
static IMMDeviceEnumeratorVtbl enumerator_vtbl = {Enumerator_QueryInterface, Enumerator_AddRef, Enumerator_Release, Enumerator_EnumAudioEndpoints,
                                                   Enumerator_GetDefaultAudioEndpoint, Enumerator_GetDevice, Enumerator_Register, Enumerator_Unregister};

// IClassFactory for CLSID_MMDeviceEnumerator
typedef struct { IClassFactory iface; LONG ref; IClassFactory *real; } Factory;
WRAP_UNKNOWN(Factory, IClassFactory, IClassFactory)
static HRESULT STDMETHODCALLTYPE Factory_QueryInterface(IClassFactory *i, REFIID riid, void **out) {
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &IID_IClassFactory)) { *out = i; Factory_AddRef(i); return S_OK; }
    return IClassFactory_QueryInterface(((Factory *)i)->real, riid, out);
}
static HRESULT STDMETHODCALLTYPE Factory_CreateInstance(IClassFactory *i, IUnknown *outer, REFIID riid, void **out) {
    *out = NULL;
    if (outer) return IClassFactory_CreateInstance(((Factory *)i)->real, outer, riid, out);
    IMMDeviceEnumerator *real;
    HRESULT hr = IClassFactory_CreateInstance(((Factory *)i)->real, NULL, &IID_IMMDeviceEnumerator, (void **)&real);
    if (FAILED(hr)) return hr;
    Enumerator *e = HeapAlloc(GetProcessHeap(), 0, sizeof *e);
    if (!e) { hr = IMMDeviceEnumerator_QueryInterface(real, riid, out); IMMDeviceEnumerator_Release(real); return hr; }
    e->iface.lpVtbl = &enumerator_vtbl; e->ref = 1; e->real = real;
    hr = Enumerator_QueryInterface(&e->iface, riid, out);
    Enumerator_Release(&e->iface);
    return hr;
}
static HRESULT STDMETHODCALLTYPE Factory_LockServer(IClassFactory *i, BOOL lock) { return IClassFactory_LockServer(((Factory *)i)->real, lock); }
static IClassFactoryVtbl factory_vtbl = {Factory_QueryInterface, Factory_AddRef, Factory_Release, Factory_CreateInstance, Factory_LockServer};

// ---------------------------------------------------------------- exports

static HMODULE real_module(void) {
    static HMODULE m;
    if (!m) m = LoadLibraryW(L"mmdevapi.dll");
    return m;
}

HRESULT WINAPI DllGetClassObject(REFCLSID clsid, REFIID riid, void **out) {
    HRESULT (WINAPI *get)(REFCLSID, REFIID, void **) = (void *)GetProcAddress(real_module(), "DllGetClassObject");
    if (!get) return CLASS_E_CLASSNOTAVAILABLE;
    if (!IsEqualCLSID(clsid, &CLSID_MMDeviceEnumerator)) return get(clsid, riid, out);
    IClassFactory *real;
    HRESULT hr = get(clsid, &IID_IClassFactory, (void **)&real);
    if (FAILED(hr)) return hr;
    Factory *f = HeapAlloc(GetProcessHeap(), 0, sizeof *f);
    if (!f) { hr = IClassFactory_QueryInterface(real, riid, out); IClassFactory_Release(real); return hr; }
    f->iface.lpVtbl = &factory_vtbl; f->ref = 1; f->real = real;
    hr = Factory_QueryInterface(&f->iface, riid, out);
    Factory_Release(&f->iface);
    note("enumerator class handed out (pid %lu)\n", GetCurrentProcessId());
    return hr;
}

HRESULT WINAPI DllCanUnloadNow(void) { return S_FALSE; }
